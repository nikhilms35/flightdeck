"""Timeline view of a log: one strip chart per channel on a shared time axis, like a flight data recorder.

A flight-mode band runs along the top, and arm/disarm, failsafes, crashes and other errors are drawn as
vertical lines through every chart, so you can see what each channel was doing at that moment."""
import numpy as np
import pyqtgraph as pg
from PySide6.QtCore import Qt
from PySide6.QtWidgets import QHBoxLayout, QScrollArea, QVBoxLayout, QWidget

from .. import analyzer
from .. import plots
from ..widgets import button, label, set_kind

ROW_H = 150          # pixel height of each chart
BAND_H = 46          # flight-mode band
RED = "#e66767"
AMBER = "#c98500"
DIM = "#898781"
MODE_COLOURS = {"STABILIZE": "#3987e5", "ACRO": "#9085e9", "ALT_HOLD": "#199e70", "LOITER": "#008300",
                "POSHOLD": "#199e70", "RTL": "#d55181", "SMART_RTL": "#d55181", "LAND": AMBER, "AUTO": "#d95926",
                "GUIDED": "#d95926", "BRAKE": "#e66767"}


def _dash(colour, width=1.4):
    return pg.mkPen(colour, width=width, style=Qt.DashLine)


def motor_channels(params):
    """RCOU channel numbers driving motors, from SERVOn_FUNCTION 33..40 (Motor1..8); quad 1-4 if unknown."""
    chans = sorted((int(k[5:-9]), int(v) - 32) for k, v in params.items()
                   if k.startswith("SERVO") and k.endswith("_FUNCTION") and k[5:-9].isdigit() and 33 <= v <= 40)
    return [c for c, _motor in sorted(chans, key=lambda x: x[1])] or [1, 2, 3, 4]


def events(d):
    """[(t, short label, colour)] for arm/disarm and every ERR record that isn't a 'cleared'."""
    out = []
    t, st = analyzer._col(d, "ARM", "ArmState")
    if t is not None:
        out += [(float(ti), "Armed" if s else "Disarmed", DIM) for ti, s in zip(t, st)]
    else:
        t, ev = analyzer._col(d, "EV", "Id")
        if t is not None:
            out += [(float(ti), "Armed" if e != analyzer.EV_DISARMED else "Disarmed", DIM)
                    for ti, e in zip(t, ev) if e in (analyzer.EV_ARMED, analyzer.EV_AUTO_ARMED, analyzer.EV_DISARMED)]
    t, sub = analyzer._col(d, "ERR", "Subsys")
    if t is not None:
        _, code = analyzer._col(d, "ERR", "ECode")
        for ti, s, e in zip(t, sub.astype(int), code.astype(int)):
            if e == 0:
                continue
            if s == 10 and hasattr(d, "firmware"):
                txt = f"{d.firmware.log_mode_name(e)} refused"
            elif s == 12:
                txt = "Crash" if e == 1 else "Loss of control"
            else:
                txt = analyzer.ERR_SUBSYS.get(s, f"Error {s}")
            out.append((float(ti), txt, RED if s in analyzer.SERIOUS_ERR else AMBER))
    t, ev = analyzer._col(d, "EV", "Id")
    if t is not None:
        out += [(float(ti), "Motor stop", AMBER) for ti, e in zip(t, ev) if e == 54]
    return sorted(out)


def channels(d):
    """Charts to draw: (title, unit, [(msg, field, colour, dashed, wraps±180[, legend name])], y-range or None, [(y, label, colour)])."""
    p = d.params or {}
    mot = motor_channels(p)
    rc = {k: int(p.get(f"RCMAP_{k}", dflt)) for k, dflt in (("ROLL", 1), ("PITCH", 2), ("THROTTLE", 3), ("YAW", 4))}
    volt_refs = [(p[k], f"{lbl} {p[k]:.2f} V", c) for k, lbl, c in
                 (("BATT_LOW_VOLT", "low failsafe", AMBER), ("BATT_CRT_VOLT", "critical", RED)) if p.get(k)]
    S = plots.SERIES
    ch = [
        ("Altitude", "m, above home", [("CTUN", "DAlt", DIM, True, False), ("CTUN", "Alt", S[0], False, False)],
         None, []),
        ("Battery voltage", "V", [("BAT", "Volt", S[0], False, False)], None, volt_refs),
        ("Current", "A", [("BAT", "Curr", S[3], False, False)], None, []),
        ("Roll", "° · dashed = wanted", [("ATT", "DesRoll", DIM, True, False), ("ATT", "Roll", S[0], False, True)],
         None, []),
        ("Pitch", "° · dashed = wanted", [("ATT", "DesPitch", DIM, True, False), ("ATT", "Pitch", S[0], False, True)],
         None, []),
        ("Motor outputs", "µs",
         [("RCOU", f"C{c}", S[i % len(S)], False, False, f"M{i + 1}") for i, c in enumerate(mot)],
         (p.get("MOT_PWM_MIN") or 1000, p.get("MOT_PWM_MAX") or 2000), []),
        ("Pilot sticks", "µs",
         [("RCIN", f"C{rc['THROTTLE']}", S[2], False, False, "Throttle"),
          ("RCIN", f"C{rc['PITCH']}", S[4], False, False, "Pitch"),
          ("RCIN", f"C{rc['ROLL']}", S[6], False, False, "Roll")], (950, 2050), []),
        ("Vibration", "m/s²", [("VIBE", "VibeX", S[0], False, False, "X"), ("VIBE", "VibeY", S[1], False, False, "Y"),
                               ("VIBE", "VibeZ", S[2], False, False, "Z")], None, [(30, "30 = too high", RED)]),
    ]
    return [c for c in ch if any(d.series(m, f) is not None for m, f, *_ in c[2])]


def _wrap_break(t, y):
    """Insert NaN where an angle wraps through ±180 so the line doesn't streak across the chart."""
    jumps = np.where(np.abs(np.diff(y)) > 180)[0]
    if not len(jumps):
        return t, y
    return np.insert(t, jumps + 1, np.nan), np.insert(y, jumps + 1, np.nan)


class TimelineView(QWidget):
    def __init__(self):
        super().__init__()
        self.data = None
        lay = QVBoxLayout(self)
        lay.setContentsMargins(0, 0, 0, 0)
        lay.setSpacing(8)
        bar = QHBoxLayout()
        self.rng_btns = {}
        for key, txt in (("all", "Whole log"), ("armed", "Armed"), ("end", "Last 10 s armed")):
            b = button(txt, "ghost", lambda _=False, k=key: self.set_range(k))
            self.rng_btns[key] = b
            bar.addWidget(b)
        bar.addStretch()
        self.hint = label("Drag to pan, scroll to zoom. Red lines are failsafes and crashes.", "Faint")
        bar.addWidget(self.hint)
        lay.addLayout(bar)
        self.glw = pg.GraphicsLayoutWidget()
        self.glw.setBackground(plots.SURFACE)
        self.glw.ci.setSpacing(4)
        scroll = QScrollArea()
        scroll.setWidgetResizable(True)
        scroll.setWidget(self.glw)
        lay.addWidget(scroll, 1)
        self.first = None
        self._xh = []

    def show_log(self, d):
        self.data = d
        self.glw.clear()
        self._xh = []
        self.first = None
        if d is None:
            return
        end = max((r["t"][-1] for r in d.msgs.values() if len(r["t"])), default=0.0)
        self.end = end
        self.armed = analyzer._armed_intervals(d, end)
        evs = events(d)
        chs = channels(d)

        # flight-mode band
        band = self.glw.addPlot(row=0, col=0)
        plots.style_plot(band, "Flight mode")
        band.hideAxis("left")
        band.getAxis("bottom").setStyle(showValues=False)
        band.setMouseEnabled(y=False)
        band.setYRange(0, 1, padding=0)
        band.setMaximumHeight(BAND_H)
        band.setMinimumHeight(BAND_H)
        modes = list(d.modes) + [(end, None)]
        for (t0, name), (t1, _) in zip(modes, modes[1:]):
            if t1 <= t0 or name is None:
                continue
            col = MODE_COLOURS.get(str(name).upper(), DIM)
            rect = pg.LinearRegionItem((t0, t1), movable=False, brush=pg.mkBrush(col + "aa"), pen=pg.mkPen(None))
            band.addItem(rect)
            txt = pg.TextItem(str(name).title(), color="#ffffff", anchor=(0, 0.5))
            txt.setPos(t0, 0.5)
            band.addItem(txt)
        for t, _txt, col in evs:
            band.addItem(pg.InfiniteLine(pos=t, angle=90, pen=pg.mkPen(col, width=1.5)), ignoreBounds=True)
        self.first = band
        band.setXRange(0, end, padding=0.01)

        # one chart per channel; event labels only on the first, staggered so neighbours don't overlap
        for row, (title, unit, series, yr, refs) in enumerate(chs, start=1):
            p = self.glw.addPlot(row=row, col=0)
            plots.style_plot(p, title, unit)
            p.setMinimumHeight(ROW_H)
            p.setMouseEnabled(y=False)
            curves = []
            if sum(len(se) > 5 for se in series) > 1:
                plots.legend(p, ["", ""])
            for msg, fld, col, dashed, wraps, *name in series:
                s = d.series(msg, fld)
                if s is None:
                    continue
                t, y = s
                if wraps:
                    t, y = _wrap_break(t, y)
                c = p.plot(t, y, pen=_dash(col) if dashed else pg.mkPen(col, width=2), connect="finite",
                           name=name[0] if name else None)
                if len(t) > 20000:
                    p.setDownsampling(auto=True, mode="peak")
                    p.setClipToView(True)
                curves.append((f"{msg}.{fld}", c))
            for y, txt, col in refs:
                p.addItem(pg.InfiniteLine(pos=y, angle=0, pen=_dash(col, 1.2),
                                          label=txt, labelOpts=dict(position=0.98, color=col, anchors=[(1, 1), (1, 1)])),
                          ignoreBounds=yr is not None)
            for i, (t, txt, col) in enumerate(evs):
                lbl = dict(label=txt, labelOpts=dict(position=0.92 - 0.16 * (i % 4), color=col,
                                                     fill=(18, 18, 20, 220))) if row == 1 else {}
                p.addItem(pg.InfiniteLine(pos=t, angle=90, pen=pg.mkPen(col, width=1.2,
                                          style=Qt.SolidLine if col != DIM else Qt.DashLine), **lbl),
                          ignoreBounds=True)
            if yr:
                p.setYRange(*yr, padding=0.04)
            else:
                p.setAutoVisible(y=True)   # rescale Y to what's on screen when zoomed in
            p.setXLink(band)
            self._xh.append(plots.Crosshair(p, lambda cs=curves: cs, "{:.1f}"))
            if row == len(chs):
                p.setLabel("bottom", "seconds since log start", color=plots.MUTED)
            else:
                p.getAxis("bottom").setStyle(showValues=False)
        self.glw.setMinimumHeight(BAND_H + ROW_H * len(chs) + 60)
        self.set_range("armed" if self.armed else "all")

    def set_range(self, key):
        if self.first is None:
            return
        for k, b in self.rng_btns.items():
            set_kind(b, "primary" if k == key else "ghost")
        if key == "armed" and self.armed:
            a, b = self.armed[0][0], self.armed[-1][1]
            pad = max(2.0, 0.05 * (b - a))
            self.first.setXRange(max(0, a - pad), min(self.end, b + pad), padding=0)
        elif key == "end" and self.armed:
            b = self.armed[-1][1]
            self.first.setXRange(max(0, b - 10), min(self.end, b + 2), padding=0)
        else:
            self.first.setXRange(0, self.end, padding=0.01)
