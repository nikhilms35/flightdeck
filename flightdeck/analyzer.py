"""Automatic health check of a DataFlash log, in the spirit of Mission Planner's "Auto Analysis".

Each check looks at the log (mostly the armed part of it) and returns a Finding with a level:
ok, warn, fail, info (just facts) or na (the log has no data for it). Thresholds follow the ArduPilot wiki
where it gives one (vibration, EKF, GPS); the rest are conservative rules of thumb and are worded that way.

Also usable from a terminal:  python -m flightdeck.analyzer log.bin [more.bin …]
"""
import math
import re
from dataclasses import dataclass, field

import numpy as np

LEVELS = ["ok", "info", "na", "warn", "fail"]          # ordered by severity for the overall verdict
LEVEL_TEXT = {"ok": "OK", "info": "INFO", "na": "N/A", "warn": "WARN", "fail": "FAIL"}

# AP_Logger LogErrorSubsystem
ERR_SUBSYS = {
    1: "Main", 2: "Radio", 3: "Compass", 4: "Optical flow", 5: "Radio failsafe", 6: "Battery failsafe",
    7: "GPS failsafe", 8: "GCS failsafe", 9: "Fence failsafe", 10: "Flight mode change", 11: "GPS",
    12: "Crash check", 13: "Flip", 14: "Autotune", 15: "Parachute", 16: "EKF check", 17: "EKF failsafe",
    18: "Barometer", 19: "CPU load watchdog", 20: "ADS-B failsafe", 21: "Terrain data", 22: "Navigation",
    23: "Terrain failsafe", 24: "EKF primary changed", 25: "Thrust loss", 26: "Sensor failsafe",
    27: "Leak failsafe", 28: "Pilot input", 29: "Vibration failsafe", 30: "Internal error",
    31: "Dead-reckoning failsafe",
}
ERR_CODE = {
    (2, 2): "radio late frame", (10, 1): "mode change refused", (11, 2): "GPS glitch",
    (12, 1): "crash detected", (12, 2): "loss of control", (16, 2): "bad EKF variance",
    (18, 4): "baro unhealthy", (25, 1): "thrust loss detected", (22, 2): "failed to set destination",
}
SERIOUS_ERR = {5, 6, 7, 8, 9, 12, 17, 19, 23, 25, 26, 29, 30, 31}

EV_ARMED, EV_DISARMED, EV_AUTO_ARMED = 10, 11, 15
EV_NAMES = {54: "motor emergency stop", 60: "EKF altitude reset", 62: "EKF yaw reset", 19: "GPS lost"}

FRAME_MOTORS = {"QUAD": 4, "HEXA": 6, "OCTA": 8, "OCTAQUAD": 8, "Y6": 6, "TRI": 3, "DODECAHEXA": 12,
                "DECA": 10, "BICOPTER": 2}


@dataclass
class Finding:
    key: str
    title: str
    level: str
    summary: str
    details: list = field(default_factory=list)
    charts: list = None     # same shape as logs.PRESETS values: [[(MSG, Field), …], …]
    t: float = None         # time of interest (s since log start)


@dataclass
class Report:
    findings: list
    facts: dict

    @property
    def verdict(self):
        return max((f.level for f in self.findings), key=LEVELS.index, default="na")

    def counts(self):
        return {lv: sum(f.level == lv for f in self.findings) for lv in ("fail", "warn", "ok")}

    def to_markdown(self, name=""):
        c = self.counts()
        out = [f"# Log analysis{(': ' + name) if name else ''}", "",
               f"**Verdict: {LEVEL_TEXT[self.verdict]}** — {c['fail']} fail, {c['warn']} warn, {c['ok']} ok", ""]
        for k, v in self.facts.items():
            out.append(f"- {k}: {v}")
        out.append("")
        for f in sorted(self.findings, key=lambda f: -LEVELS.index(f.level)):
            out.append(f"## [{LEVEL_TEXT[f.level]}] {f.title}")
            out.append(f.summary)
            out += [f"- {d}" for d in f.details]
            out.append("")
        return "\n".join(out)


# ---------------------------------------------------------------- helpers
def _rec(d, msg):
    return d.msgs.get(msg) or d.msgs.get(f"{msg}[0]")


def _col(d, msg, fld):
    r = _rec(d, msg)
    if r is None or fld not in r or not len(r["t"]):
        return None, None
    ok = np.isfinite(r[fld])
    if not ok.any():
        return None, None
    return r["t"][ok], r[fld][ok]


def _peak(v):
    """a 'maximum' that ignores the odd corrupt sample (logs on SPI flash often have a few)."""
    return float(np.percentile(v, 99.9)) if len(v) > 200 else float(np.max(v))


def _low(v):
    return float(np.percentile(v, 0.1)) if len(v) > 200 else float(np.min(v))


def fmt_t(t):
    return f"{int(t // 60)}:{t % 60:04.1f}" if t is not None else "—"


def _worst(*levels):
    return max(levels, key=LEVELS.index)


def _armed_intervals(d, end):
    """[(t_arm, t_disarm)] from ARM messages (newer firmware) or ARMED/DISARMED events."""
    edges = []
    t, st = _col(d, "ARM", "ArmState")
    if t is not None:
        edges = [(ti, bool(s)) for ti, s in zip(t, st)]
    else:
        t, ev = _col(d, "EV", "Id")
        if t is not None:
            edges = [(ti, e in (EV_ARMED, EV_AUTO_ARMED)) for ti, e in zip(t, ev)
                     if e in (EV_ARMED, EV_AUTO_ARMED, EV_DISARMED)]
    out, start = [], None
    for ti, armed in sorted(edges):
        if armed and start is None:
            start = ti
        elif not armed and start is not None:
            out.append((start, ti))
            start = None
    if start is not None:
        out.append((start, end))
    return out


def _mask(t, intervals):
    m = np.zeros(len(t), dtype=bool)
    for a, b in intervals:
        m |= (t >= a) & (t <= b)
    return m


class _Ctx:
    def __init__(self, d):
        self.d = d
        self.params = getattr(d, "params", {}) or {}
        self.end = max((r["t"][-1] for r in d.msgs.values() if len(r["t"])), default=0.0)
        self.armed = _armed_intervals(d, self.end)
        self.armed_time = sum(b - a for a, b in self.armed)
        # "flying": armed and throttle out well above idle (relative to the learned hover throttle,
        # because a light 5" quad can hover at 13%)
        t, tho = _col(d, "CTUN", "ThO")
        self.fly = []
        if t is not None and self.armed:
            hover = self.params.get("MOT_THST_HOVER") or 0.35
            m = _mask(t, self.armed) & (tho > max(0.05, 0.5 * hover))
            self.fly = _runs(t, m)
        # armed and spinning but never climbed: bench test with props off, or a failed take-off
        self.grounded = False
        if self.fly:
            ta, alt = self.sel("CTUN", "Alt", "fly")
            if ta is not None and len(alt):
                self.grounded = float(np.percentile(alt, 99) - np.percentile(alt, 1)) < 1.0
        texts = [x for _, x in d.texts]
        self.frame = next((x.split("Frame:", 1)[1].strip() for x in texts if "Frame:" in x), "")
        self.fw_text = getattr(d, "fw_text", "") or ""

    def sel(self, msg, fld, when="armed"):
        """values of MSG.fld restricted to armed (or flying) time; falls back to the whole log if never armed."""
        t, v = _col(self.d, msg, fld)
        if t is None:
            return None, None
        iv = self.fly if when == "fly" else self.armed
        if when == "all" or not iv:
            if when == "fly":
                return None, None
            return t, v
        m = _mask(t, iv)
        return t[m], v[m]

    @property
    def scope(self):
        return "while armed" if self.armed else "over the whole log (never armed)"


def _runs(t, m):
    """contiguous True runs of mask m as (t_start, t_end)."""
    out, start = [], None
    for ti, on in zip(t, m):
        if on and start is None:
            start = ti
        elif not on and start is not None:
            out.append((start, ti))
            start = None
    if start is not None:
        out.append((start, t[-1]))
    return out


# ---------------------------------------------------------------- checks
def check_arming(c):
    texts = c.d.texts
    reasons = {}
    for _, x in texts:
        m = re.match(r"MSG: (PreArm|Arm): (.*)", x)
        if m:
            reasons[m.group(2)] = reasons.get(m.group(2), 0) + 1
    det = [f"{r}  (×{n})" for r, n in sorted(reasons.items(), key=lambda kv: -kv[1])]
    if not c.armed:
        if reasons:
            return Finding("arming", "Arming", "fail", "The vehicle never armed in this log. The flight controller "
                           "refused because of:", det)
        return Finding("arming", "Arming", "info", "The vehicle was not armed in this log (bench / USB session).")
    n = len(c.armed)
    s = f"Armed {n} time{'s' if n > 1 else ''} for {c.armed_time / 60:.1f} min in total"
    s += f", about {sum(b - a for a, b in c.fly) / 60:.1f} min of it flying." if c.fly else "."
    if reasons:
        return Finding("arming", "Arming", "info", s + " Arming was refused at least once first:", det)
    return Finding("arming", "Arming", "ok", s)


def check_vibration(c):
    rows, level, charts = [], "ok", []
    insts = sorted(k for k in c.d.msgs if k.startswith("VIBE")) or []
    if not insts:
        return Finding("vibe", "Vibration", "na", "No VIBE messages in this log.")
    for k in insts:
        name = "IMU" + (k[5:-1] if "[" in k else "0")
        m = k
        peaks = []
        for ax in ("VibeX", "VibeY", "VibeZ"):
            t, v = c.sel(m, ax)
            if t is None or not len(v):
                continue
            p95, mx = float(np.percentile(v, 95)), _peak(v)
            peaks.append((ax[-1], p95, mx))
        if not peaks:
            continue
        worst = max(p for _, p, _ in peaks)
        lv = "fail" if worst > 60 else "warn" if worst > 30 else "ok"
        level = _worst(level, lv)
        rows.append(f"{name}: " + ", ".join(f"{a} {p:.1f} (peak {x:.0f})" for a, p, x in peaks) + " m/s²")
        t, clip = c.sel(m, "Clip")
        if t is not None and len(clip):
            n = float(clip.max() - clip.min())
            if n > 0:
                level = _worst(level, "fail" if n > 100 else "warn")
                rows.append(f"{name}: accelerometer clipped {n:.0f} times — the sensor hit its ±16 g limit")
    charts = [[("VIBE", "VibeX"), ("VIBE", "VibeY"), ("VIBE", "VibeZ")], [("VIBE", "Clip")]]
    summ = {"ok": f"Vibration is low {c.scope} (95th percentile under 30 m/s²).",
            "warn": f"Vibration is elevated {c.scope}. Under 30 m/s² is good; above 30 can disturb altitude and "
                    "position hold. Check props for damage/balance, motor bearings and FC soft-mounting.",
            "fail": f"Vibration is too high {c.scope}. Above 60 m/s² (or clipping) the EKF can lose its altitude "
                    "estimate and the copter may climb away or drift. Fix before flying in auto modes."}[level]
    return Finding("vibe", "Vibration", level, summ, rows, charts)


def check_battery(c):
    t, v = c.sel("BAT", "Volt")
    tall, vall = _col(c.d, "BAT", "Volt")
    if tall is None:
        return Finding("batt", "Battery", "na", "No BAT messages — no battery monitor is configured (BATT_MONITOR).")
    if np.nanmax(vall) < 1.0:
        return Finding("batt", "Battery", "warn", "The battery monitor reads 0 V for the whole log. Set "
                       "BATT_MONITOR and check the voltage divider (BATT_VOLT_MULT), or the pack was not plugged in "
                       "(USB only).", charts=[[("BAT", "Volt")]])
    rest = float(np.nanmedian(vall[: max(5, len(vall) // 50)]))
    cells = int(round(c.params.get("BATT_CELL_COUNT", 0) or 0)) or max(1, math.ceil(rest / 4.25))
    vmin = _low(v) if len(v) else rest
    tmin = float(t[int(np.argmin(np.abs(v - vmin)))]) if len(v) else None
    per_min, per_rest = vmin / cells, rest / cells
    sag = per_rest - per_min
    det = [f"Start {rest:.2f} V ({per_rest:.2f} V/cell, assumed {cells}S), lowest {vmin:.2f} V "
           f"({per_min:.2f} V/cell) at {fmt_t(tmin)}"]
    level = "ok"
    if per_min < 3.0:
        level = "fail"
        det.append("Dropped below 3.0 V/cell under load — this damages LiPo cells and risks a brownout")
    elif per_min < 3.3:
        level = "warn"
        det.append("Dropped below 3.3 V/cell under load — land earlier or use a fresher pack")
    if c.armed and sag > 0.5:
        level = _worst(level, "warn")
        det.append(f"Voltage sag {sag:.2f} V/cell between rest and load — pack may be tired or under-rated (C)")
    if per_rest < 4.0 and c.armed:
        level = _worst(level, "warn")
        det.append(f"Pack was not fully charged at the start ({per_rest:.2f} V/cell; a charged LiPo is 4.2)")
    te, sub = _col(c.d, "ERR", "Subsys")
    if te is not None:
        _, code = _col(c.d, "ERR", "ECode")
        hit = te[(sub == 6) & (code != 0)]
        if len(hit):
            level = _worst(level, "warn")
            low = c.params.get("BATT_LOW_VOLT", 0)
            det.append(f"Battery failsafe at {fmt_t(hit[0])}" +
                       (f" (BATT_LOW_VOLT {low:.2f} V = {low / cells:.2f} V/cell)" if low else ""))
            if c.params.get("BATT_FS_VOLTSRC", 1) == 0 and sag > 0.25:
                det.append("BATT_FS_VOLTSRC = 0 compares the raw voltage, so normal sag under load trips the "
                           "failsafe. Consider BATT_FS_VOLTSRC = 1 (sag-compensated voltage)")
    _, cur = c.sel("BAT", "Curr")
    _, tot = _col(c.d, "BAT", "CurrTot")
    charts = [[("BAT", "Volt")]]
    if cur is not None and len(cur) and np.nanmax(cur) > 0.2:
        det.append(f"Current: mean {np.nanmean(cur):.1f} A, peak {_peak(cur):.1f} A; "
                   f"used {_peak(tot):.0f} mAh")
        charts.append([("BAT", "Curr")])
    elif c.armed:
        det.append("No current reading — set BATT_AMP_PERVLT/BATT_CURR_PIN to log mAh used")
    summ = {"ok": "Battery voltage stayed healthy.", "warn": "Battery needs attention.",
            "fail": "Battery voltage went dangerously low."}[level]
    return Finding("batt", "Battery", level, summ, det, charts, tmin)


def check_power(c):
    t, vcc = c.sel("POWR", "Vcc")
    if t is None or not len(vcc):
        return Finding("power", "Board power (5 V)", "na", "This board does not log its 5 V supply (no POWR.Vcc).")
    lo, hi = _low(vcc), _peak(vcc)
    det = [f"Vcc {lo:.2f} – {hi:.2f} V {c.scope}"]
    level = "ok"
    if lo < 4.5 or hi > 5.6:
        level = "fail"
    elif lo < 4.75 or hi > 5.4 or hi - lo > 0.3:
        level = "warn"
    summ = {"ok": "The flight controller's 5 V supply was stable.",
            "warn": "The 5 V supply moved more than it should. Check the BEC / power module and that servos or "
                    "LEDs are not loading the FC's 5 V rail.",
            "fail": "The 5 V supply went out of range — a brownout risk. Fix the BEC / power module."}[level]
    return Finding("power", "Board power (5 V)", level, summ, det, [[("POWR", "Vcc")]],
                   float(t[int(np.argmin(vcc))]))


def check_compass(c):
    t, x = c.sel("MAG", "MagX")
    if t is None or not len(x):
        return Finding("compass", "Compass", "na", "No MAG messages — no compass, or compass logging is off.")
    _, y = c.sel("MAG", "MagY")
    _, z = c.sel("MAG", "MagZ")
    mag = np.sqrt(x ** 2 + y ** 2 + z ** 2)
    med = float(np.median(mag))
    det, level = [f"Field strength median {med:.0f} mGauss, range {np.min(mag):.0f} – {np.max(mag):.0f}"], "ok"
    if med < 150 or med > 800:
        level = "warn"
        det.append("Field strength is unusual (Earth's field is ~250–650 mGauss) — recalibrate, check offsets")
    _, h = c.sel("MAG", "Health")
    if h is not None and len(h) and np.any(h == 0):
        level = "fail"
        det.append("Compass reported unhealthy during the log")
    # interference: how much the field length changes with throttle while flying
    tf, xf = c.sel("MAG", "MagX", "fly")
    if tf is not None and len(xf) > 20 and c.armed:
        tm, xm = c.sel("MAG", "MagX")
        _, ym = c.sel("MAG", "MagY")
        _, zm = c.sel("MAG", "MagZ")
        mm = np.sqrt(xm ** 2 + ym ** 2 + zm ** 2)
        idle = mm[~_mask(tm, c.fly)]
        flying = mm[_mask(tm, c.fly)]
        if len(idle) > 5 and len(flying) > 5:
            base = float(np.median(idle))
            pct = 100 * float(np.percentile(np.abs(flying - base), 95)) / base
            det.append(f"Field changes by up to {pct:.0f}% with motors running (interference)")
            if pct > 50:
                level = _worst(level, "fail")
            elif pct > 30:
                level = _worst(level, "warn")
    summ = {"ok": "Compass readings look sane.",
            "warn": "Compass may be affected by interference or a poor calibration. Move it away from power "
                    "wires/ESCs, then redo calibration and CompassMot.",
            "fail": "Compass problem — expect toilet-bowling or heading errors in Loiter/Auto. Fix before flying "
                    "GPS modes."}[level]
    return Finding("compass", "Compass", level, summ, det, [[("MAG", "MagX"), ("MAG", "MagY"), ("MAG", "MagZ")]])


def check_gps(c):
    t, ns = c.sel("GPS", "NSats")
    if t is None or not len(ns):
        return Finding("gps", "GPS", "na", "No GPS messages — no GPS fitted, or it never sent data.")
    _, hd = c.sel("GPS", "HDop")
    _, st = c.sel("GPS", "Status")
    det = [f"Satellites {int(np.min(ns))} – {int(np.max(ns))}, HDop {np.min(hd):.2f} – {np.max(hd):.2f} {c.scope}"]
    level = "ok"
    nofix = float(np.mean(st < 3)) if st is not None and len(st) else 0
    if nofix > 0:
        det.append(f"No 3D fix for {nofix * 100:.0f}% of the time")
        level = "fail" if c.armed and nofix > 0.05 else "warn"
    if np.min(ns) < 6:
        level = _worst(level, "fail" if c.armed else "warn")
    elif np.min(ns) < 10 or np.max(hd) > 2.0:
        level = _worst(level, "warn")
    if not c.armed and level != "ok":
        det.append("Not armed: a GPS still acquiring satellites on the bench is normal")
    summ = {"ok": "GPS had a good fix.",
            "warn": "GPS quality was marginal — wait longer for satellites before arming, or move the GPS away "
                    "from the video transmitter / USB / FC.",
            "fail": "GPS was poor — position modes (Loiter, RTL, Auto) were unreliable."}[level]
    return Finding("gps", "GPS", level, summ, det, [[("GPS", "NSats")], [("GPS", "HDop")]])


def check_ekf(c):
    names = {"SV": "velocity", "SP": "position", "SH": "height", "SM": "compass"}
    t0, _ = _col(c.d, "XKF4", "SV")
    if t0 is None:
        return Finding("ekf", "EKF (position estimate)", "na", "No XKF4 messages (EKF3 logging off).")
    det, level, tmax, worst = [], "ok", None, 0
    for f, nm in names.items():
        t, v = c.sel("XKF4", f)
        if t is None or not len(v):
            continue
        if not c.armed:   # skip the EKF's own start-up
            keep = t > t[0] + 15
            t, v = t[keep], v[keep]
            if not len(v):
                continue
        mx, p99 = _peak(v), float(np.percentile(v, 99))
        if mx > worst:
            worst, tmax = mx, float(t[int(np.argmin(np.abs(v - mx)))])
        det.append(f"{nm}: peak {mx:.2f}, 99% under {p99:.2f}")
        if p99 > 1.0:
            level = _worst(level, "fail")
        elif mx > 1.0 or p99 > 0.7:
            level = _worst(level, "warn")
    t, ev = _col(c.d, "EV", "Id")
    if t is not None:
        for code in (60, 62):
            n = int(np.sum(ev == code))
            if n:
                det.append(f"{EV_NAMES[code]} ×{n}")
                level = _worst(level, "warn")
    summ = {"ok": "EKF innovations stayed low — the sensors agreed with each other.",
            "warn": "The EKF briefly distrusted a sensor (innovation test ratio near or over 1). Usually compass "
                    "or GPS; see which line is highest.",
            "fail": "The EKF repeatedly rejected sensor data — this is what triggers EKF failsafe and "
                    "uncommanded movement."}[level]
    charts = [[("XKF4", "SV"), ("XKF4", "SP"), ("XKF4", "SH"), ("XKF4", "SM")]]
    return Finding("ekf", "EKF (position estimate)", level, summ, det, charts, tmax)


def check_attitude(c):
    if not c.fly:
        return Finding("att", "Attitude control", "na", "Needs a log with flight (armed, throttle above idle).")
    if c.grounded:
        return Finding("att", "Attitude control", "info", "The motors ran but the vehicle never climbed more than 1 m "
                       "(bench test, or a failed take-off), so this check was skipped.")
    det, level, tworst, eworst = [], "ok", None, 0
    for ax in ("Roll", "Pitch", "Yaw"):
        t, des = c.sel("ATT", "Des" + ax, "fly")
        _, act = c.sel("ATT", ax, "fly")
        if t is None or not len(des):
            continue
        err = np.abs((des - act + 180) % 360 - 180)
        p95, mx = float(np.percentile(err, 95)), _peak(err)
        if mx > eworst:
            eworst, tworst = mx, float(t[int(np.argmin(np.abs(err - mx)))])
        det.append(f"{ax}: error 95% under {p95:.1f}°, peak {mx:.1f}°")
        lim = 2.0 if ax == "Yaw" else 1.0
        if p95 > 10 * lim or mx > 45:
            level = _worst(level, "fail")
        elif p95 > 4 * lim or mx > 20 * lim:
            level = _worst(level, "warn")
    summ = {"ok": "The copter followed the requested attitude closely.",
            "warn": "Attitude tracking is loose. Could be tuning (run AutoTune), a weak motor, or flying at the "
                    "limit of the frame.",
            "fail": "The copter did not follow the requested attitude — possible loss of control, motor/ESC "
                    "failure or very bad tuning. Check the motor outputs at the marked time."}[level]
    charts = [[("ATT", "DesRoll"), ("ATT", "Roll")], [("ATT", "DesPitch"), ("ATT", "Pitch")]]
    return Finding("att", "Attitude control", level, summ, det, charts, tworst)


def check_motors(c):
    if not c.fly:
        return Finding("motors", "Motors", "na", "Needs a log with flight (armed, throttle above idle).")
    if c.grounded:
        return Finding("motors", "Motors", "info", "The motors ran but the vehicle never climbed more than 1 m "
                       "(bench test, or a failed take-off), so this check was skipped.")
    up = c.frame.split("/")[0].upper() if c.frame else ""
    n = FRAME_MOTORS.get(up, 4)
    lo = c.params.get("MOT_PWM_MIN") or 1000
    hi = c.params.get("MOT_PWM_MAX") or 2000
    if not lo or not hi or hi <= lo:
        lo, hi = 1000, 2000
    outs = []
    for i in range(1, n + 1):
        t, v = c.sel("RCOU", f"C{i}", "fly")
        if t is None or not len(v):
            break
        outs.append((v - lo) / (hi - lo))
    if not outs:
        return Finding("motors", "Motors", "na", "No RCOU data while flying.")
    o = np.vstack(outs)
    sat = float(np.mean(np.any(o > 0.97, axis=0)))
    means = o.mean(axis=1)
    spread = float(means.max() - means.min())
    det = [f"{n} motors ({c.frame or 'frame not logged, assumed quad'}); average output " +
           ", ".join(f"M{i + 1} {m * 100:.0f}%" for i, m in enumerate(means)),
           f"At least one motor at full output {sat * 100:.1f}% of flying time"]
    level = "ok"
    if sat > 0.10:
        level = "fail"
    elif sat > 0.02:
        level = "warn"
    if spread > 0.15:
        level = _worst(level, "fail")
        det.append(f"M{int(means.argmax()) + 1} works {spread * 100:.0f}% harder than M{int(means.argmin()) + 1}")
    elif spread > 0.08:
        level = _worst(level, "warn")
        det.append(f"M{int(means.argmax()) + 1} works {spread * 100:.0f}% harder than M{int(means.argmin()) + 1}")
    hov = c.params.get("MOT_THST_HOVER")
    if hov:
        det.append(f"Learned hover throttle {hov * 100:.0f}%" + (" — underpowered, little headroom"
                                                                   if hov > 0.6 else ""))
        if hov > 0.6:
            level = _worst(level, "warn")
    summ = {"ok": "Motors had headroom and shared the load evenly.",
            "warn": "Motors are near their limits or unevenly loaded. An imbalance usually means the centre of "
                    "gravity is off, a motor is twisted, or a prop/motor is weaker than the others.",
            "fail": "Motors saturated or were badly unbalanced — the copter is at risk of losing control. "
                    "Check props, motors and ESCs, and the weight."}[level]
    charts = [[("RCOU", f"C{i}") for i in range(1, min(n, 8) + 1)]]
    return Finding("motors", "Motors", level, summ, det, charts)


def check_radio(c):
    t, lq = c.sel("RSSI", "RXLQ")
    det, level = [], "ok"
    if t is not None and len(lq) and np.nanmax(lq) > 0:
        mn = float(np.nanmin(lq))
        det.append(f"Link quality {mn:.0f} – {np.nanmax(lq):.0f}% {c.scope}")
        if c.armed:
            level = "fail" if mn < 30 else "warn" if mn < 60 else "ok"
    else:
        t2, r = c.sel("RSSI", "RXRSSI")
        if t2 is None or not len(r):
            return Finding("radio", "RC link", "na", "No RSSI data.")
        det.append(f"RSSI {np.nanmin(r):.2f} – {np.nanmax(r):.2f} (no link-quality value logged)")
    te, sub = _col(c.d, "ERR", "Subsys")
    if te is not None:
        _, code = _col(c.d, "ERR", "ECode")
        n = int(np.sum((sub == 5) & (code != 0)))
        if n:
            level = "fail"
            det.append(f"Radio failsafe triggered {n} time(s)")
    summ = {"ok": "The RC link was solid.",
            "warn": "The RC link dipped. Check antenna placement and orientation, and the packet rate / range.",
            "fail": "The RC link was lost or nearly lost."}[level]
    return Finding("radio", "RC link", level, summ, det, [[("RSSI", "RXLQ")], [("RSSI", "RXRSSI")]])


def check_cpu(c):
    t, load = c.sel("PM", "Load", "all")
    if t is None or not len(load):
        return Finding("cpu", "CPU and scheduler", "na", "No PM messages.")
    det, level = [f"CPU load peak {np.max(load) / 10:.0f}%"], "ok"
    if np.max(load) > 900:
        level = "warn"
    _, ie = _col(c.d, "PM", "InE")
    if ie is not None and np.any(ie > 0):
        level = "fail"
        det.append(f"Internal error flags 0x{int(np.max(ie)):X} — report this to ArduPilot with the log")
    _, nlon = _col(c.d, "PM", "NLon")
    _, nl = _col(c.d, "PM", "NL")
    if nlon is not None and nl is not None and np.sum(nl) > 0:
        pct = 100 * float(np.sum(nlon)) / float(np.sum(nl))
        det.append(f"Long (late) main loops {pct:.2f}%")
        if pct > 5:
            level = _worst(level, "warn")
    t, dp = _col(c.d, "DSF", "Dp")
    if t is not None and _peak(dp) > 0:
        n = int(_peak(dp))
        det.append(f"{n} log messages dropped" + (" — log storage too slow; reduce LOG_BITMASK" if n > 500 else ""))
        if n > 500:
            level = _worst(level, "warn")
    summ = {"ok": "The flight controller kept up.", "warn": "The flight controller was busy or had to drop log data.",
            "fail": "The firmware reported an internal error."}[level]
    return Finding("cpu", "CPU and scheduler", level, summ, det, [[("PM", "Load")]])


def check_errors(c):
    t, sub = _col(c.d, "ERR", "Subsys")
    _, code = _col(c.d, "ERR", "ECode")
    rows, level, first = [], "ok", None
    if t is not None:
        for ti, s, e in zip(t, sub.astype(int), code.astype(int)):
            nm = ERR_SUBSYS.get(s, f"subsystem {s}")
            if e == 0:
                rows.append(f"{fmt_t(ti)}  {nm}: cleared")
                continue
            if s == 10 and hasattr(c.d, "firmware"):
                what = f"switch to {c.d.firmware.log_mode_name(e)} refused"
            else:
                what = None
            what = what or ERR_CODE.get((s, e)) or ("triggered" if "failsafe" in nm.lower() and e == 1 else f"code {e}")
            rows.append(f"{fmt_t(ti)}  {nm}: {what}")
            level = _worst(level, "fail" if s in SERIOUS_ERR else "warn")
            first = ti if first is None else first
    te, ev = _col(c.d, "EV", "Id")
    if te is not None:
        for ti, e in zip(te, ev.astype(int)):
            if e == 54:
                rows.append(f"{fmt_t(ti)}  Motor emergency stop")
                level = _worst(level, "warn")
    if not rows:
        return Finding("errors", "Errors and failsafes", "ok", "No errors or failsafes were logged.")
    summ = {"ok": "Only cleared events.", "warn": "The flight controller logged warnings.",
            "fail": "Failsafes or serious errors happened in this log."}[level]
    return Finding("errors", "Errors and failsafes", level, summ, rows[:40], None, first)


def check_filters(c):
    if not c.params:
        return Finding("filters", "Gyro filtering", "na", "No parameters in this log.")
    if "INS_HNTCH_ENABLE" not in c.params:
        return Finding("filters", "Gyro filtering", "na", "Not applicable for this firmware.")
    det = [f"INS_GYRO_FILTER {c.params.get('INS_GYRO_FILTER', 0):.0f} Hz"]
    if c.params.get("INS_HNTCH_ENABLE", 0) < 1:
        return Finding("filters", "Gyro filtering", "warn", "The harmonic notch filter is off. On multirotors it "
                       "removes motor noise from the gyros and allows a tighter tune — set it up with a "
                       "throttle- or ESC-telemetry-based notch.", det)
    det.append(f"Harmonic notch on, {c.params.get('INS_HNTCH_FREQ', 0):.0f} Hz, mode "
               f"{c.params.get('INS_HNTCH_MODE', 0):.0f}")
    return Finding("filters", "Gyro filtering", "ok", "The harmonic notch filter is enabled.", det)


def check_integrity(c):
    bb, bt = getattr(c.d, "bad_bytes", 0), getattr(c.d, "bad_time", 0)
    if not bb and not bt:
        return Finding("integrity", "Log file", "ok", "The log file is intact.")
    det = [f"{bb} corrupt bytes skipped, {bt} records with impossible timestamps dropped"]
    lv = "warn" if bb > 2000 or bt > 50 else "info"
    return Finding("integrity", "Log file", lv, "Parts of this log are corrupted (common with on-board SPI flash "
                   "when the battery is unplugged while it is still writing, or when the flash is nearly full). "
                   "Peaks are computed robustly, but values near the damaged parts may be wrong.", det)


CHECKS = [check_integrity, check_arming, check_errors, check_vibration, check_battery, check_power, check_motors,
          check_attitude, check_ekf, check_compass, check_gps, check_radio, check_cpu, check_filters]


def analyze(d):
    c = _Ctx(d)
    findings = []
    for chk in CHECKS:
        try:
            findings.append(chk(c))
        except Exception as e:   # one broken check must not hide the rest
            findings.append(Finding(chk.__name__, chk.__name__.replace("check_", "").title(), "na",
                                    f"Could not run this check: {e}"))
    if not c.armed:   # on the bench a GPS still searching or a pack being unplugged is normal
        for f in findings:
            if f.key in ("gps", "ekf", "batt", "compass") and f.level in ("warn", "fail"):
                f.level = "info"
                f.summary = "Never armed, so this is only informational: " + f.summary[0].lower() + f.summary[1:]
    facts = {}
    if c.fw_text:
        facts["Firmware"] = c.fw_text
    if c.frame:
        facts["Frame"] = c.frame
    facts["Log length"] = f"{c.end / 60:.1f} min"
    facts["Armed"] = f"{c.armed_time / 60:.1f} min" if c.armed else "never"
    t, alt = c.sel("CTUN", "Alt", "fly")
    if t is not None and len(alt):
        facts["Max altitude"] = f"{np.max(alt):.1f} m above home"
    modes = []
    for _, m in d.modes:
        if not modes or modes[-1] != m:
            modes.append(m)
    if modes:
        facts["Modes"] = " → ".join(modes[:15]) + (" …" if len(modes) > 15 else "")
    return Report(findings, facts)


def main(argv=None):
    import sys
    from .pages.logs import LogData
    paths = (argv if argv is not None else sys.argv[1:])
    if not paths:
        print("usage: python -m flightdeck.analyzer LOG.bin [LOG2.bin …]")
        return 2
    for p in paths:
        print(analyze(LogData.load(p)).to_markdown(p))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
