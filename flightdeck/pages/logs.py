import contextlib
import html
import io
import os
import re
import sys
import threading
import time
from pathlib import Path

import numpy as np
import pyqtgraph as pg
from PySide6.QtCore import QObject, Qt, Signal
from PySide6.QtWidgets import (QAbstractItemView, QApplication, QComboBox, QFileDialog, QHBoxLayout, QHeaderView,
                               QLineEdit, QMessageBox, QProgressBar, QScrollArea, QSplitter, QStackedWidget,
                               QTableWidget, QTableWidgetItem, QTreeWidget, QTreeWidgetItem, QVBoxLayout, QWidget)
from pymavlink import DFReader

from .. import analyzer
from .. import plots
from .. import firmware as fwmod
from ..widgets import Card, Pill, button, label, set_kind
from .timeline import TimelineView

LOG_DIR = Path.home() / "flightdeck" / "logs"
MAX_PLOTS = 6

# preset -> list of charts; each chart is a list of (MSG, Field) sharing one unit/axis
PRESETS = {
    "Vibration": [[("VIBE", "VibeX"), ("VIBE", "VibeY"), ("VIBE", "VibeZ")],
                  [("VIBE", "Clip"), ("VIBE", "Clip0"), ("VIBE", "Clip1"), ("VIBE", "Clip2")]],
    "Battery": [[("BAT", "Volt")], [("BAT", "Curr")], [("BAT", "CurrTot")]],
    "Roll: desired vs actual": [[("ATT", "DesRoll"), ("ATT", "Roll")]],
    "Pitch: desired vs actual": [[("ATT", "DesPitch"), ("ATT", "Pitch")]],
    "Yaw: desired vs actual": [[("ATT", "DesYaw"), ("ATT", "Yaw")]],
    "Altitude": [[("CTUN", "DAlt"), ("CTUN", "Alt")], [("CTUN", "ThO")]],
    "RC input": [[("RCIN", "C1"), ("RCIN", "C2"), ("RCIN", "C3"), ("RCIN", "C4")]],
    "Motor outputs": [[("RCOU", "C1"), ("RCOU", "C2"), ("RCOU", "C3"), ("RCOU", "C4")]],
    "GPS": [[("GPS", "NSats")], [("GPS", "HDop")]],
}


@contextlib.contextmanager
def _quiet_fd2():
    try:
        saved = os.dup(2)
        devnull = os.open(os.devnull, os.O_WRONLY)
    except OSError:
        yield
        return
    try:
        sys.stderr.flush()
        os.dup2(devnull, 2)
        yield
    finally:
        os.dup2(saved, 2)
        os.close(saved)
        os.close(devnull)


def _good_times(tus, half=8, tol_us=5_000_000):
    """Records are written in time order, so a record whose timestamp is far from the running median of the
    records around it is corrupt (SPI-flash logs often have a few). A real pause in logging moves every later
    record and so passes. Returns (good mask, first good time)."""
    from numpy.lib.stride_tricks import sliding_window_view
    n = len(tus)
    if n == 0:
        return np.zeros(0, dtype=bool), 0.0
    padded = np.r_[np.full(half, tus[0]), tus, np.full(half, tus[-1])]
    good = np.empty(n, dtype=bool)
    step = 100_000
    for i in range(0, n, step):
        j = min(n, i + step)
        med = np.median(sliding_window_view(padded[i:j + 2 * half], 2 * half + 1), axis=1)
        good[i:j] = np.abs(tus[i:j] - med) < tol_us
    t0 = float(tus[good][0]) if good.any() else float(tus[0])
    return good, t0


class LogData:
    """All numeric fields of a DataFlash .bin, as numpy arrays keyed by message type."""

    def __init__(self):
        self.msgs = {}      # type -> {"t": [], field: []}
        self.modes = []     # (t, name)
        self.texts = []     # (t, text)
        self.params = {}    # PARM name -> last value
        self.fw_text = ""   # e.g. "ArduCopter V4.7.2 (…)"
        self.analysis = None
        self.bad_bytes = 0  # corrupt bytes DFReader had to skip
        self.bad_time = 0   # records dropped because their timestamp was impossible

    @classmethod
    def load(cls, path, progress=None, default_fw=None):
        """default_fw: firmware to decode mode numbers with if the log doesn't say which vehicle wrote it."""
        d = cls()
        noise = io.StringIO()   # DFReader print()s every corrupt byte it skips
        with contextlib.redirect_stdout(noise), contextlib.redirect_stderr(noise):
            raw = d._parse(path, progress)
        d.bad_bytes = sum(int(x) for x in re.findall(r"Skipped (\d+) bad bytes", noise.getvalue()))
        good, t0 = _good_times(raw["tus"])
        d.bad_time = int((~good).sum())
        tsec = (raw["tus"] - t0) / 1e6
        for key, rec in raw["msgs"].items():
            g = np.asarray(rec.pop("_g"), dtype=np.int64)
            keep = good[g]
            out = {"t": tsec[g][keep]}
            for f, vals in rec.items():
                out[f] = np.asarray(vals, dtype=float)[keep]
            if len(out["t"]):
                d.msgs[key] = out
        d.texts = [(float(tsec[g]), txt) for g, txt in raw["texts"] if good[g]]
        d.firmware = raw["fw"] or default_fw or fwmod.DEFAULT
        d.modes = [(float(tsec[g]), d.firmware.log_mode_name(num)) for g, num in raw["modes"] if good[g]]
        return d

    def _parse(self, path, progress):
        fw = None
        msgs, texts, modes, tus_all = {}, [], [], []
        with _quiet_fd2():   # pymavlink's C indexer writes "bad header" lines straight to fd 2
            r = DFReader.DFReader_binary(str(path), zero_time_base=True)
        g = 0
        while True:
            m = r.recv_msg()
            if m is None:
                break
            typ = m.get_type()
            if typ == "PARM":
                self.params[m.Name] = m.Value
                continue
            if typ in ("FMT", "FMTU", "UNIT", "MULT"):
                continue
            tus = getattr(m, "TimeUS", None)
            if tus is None:
                continue
            if typ == "MODE":
                modes.append((g, getattr(m, "ModeNum", getattr(m, "Mode", -1))))
            if typ == "MSG" and fw is None:
                # the first messages name the firmware, e.g. "ArduPlane V4.5.7 (…)"
                txt = getattr(m, "Message", "")
                for name, key in (("ArduCopter", "copter"), ("ArduPlane", "plane"), ("ArduRover", "rover"),
                                  ("Rover", "rover"), ("ArduSub", "sub")):
                    if txt.startswith(name):
                        fw = fwmod.ALL[key]
                        self.fw_text = txt
                        break
            if typ in ("MSG", "ERR", "EV"):
                texts.append((g, f"{typ}: " + (getattr(m, "Message", "") if typ == "MSG"
                                               else ", ".join(f"{k}={getattr(m, k)}" for k in m._fieldnames
                                                              if k != "TimeUS"))))
            # instance messages (BAT[0], IMU[1]...) are kept separately by their instance
            key = typ
            inst = getattr(m, "fmt", None)
            if inst is not None and getattr(inst, "instance_field", None):
                key = f"{typ}[{getattr(m, inst.instance_field)}]"
            rec = msgs.get(key)
            if rec is None:
                rec = msgs[key] = {"_g": []}
                for f in m._fieldnames:
                    if f != "TimeUS" and isinstance(getattr(m, f), (int, float)):
                        rec[f] = []
            rec["_g"].append(g)
            for f in rec:
                if f != "_g":
                    rec[f].append(getattr(m, f, np.nan))
            tus_all.append(tus)
            g += 1
            if progress and g % 20000 == 0:
                progress(r.offset / max(r.data_len, 1))
        return {"msgs": msgs, "texts": texts, "modes": modes, "fw": fw,
                "tus": np.asarray(tus_all, dtype=np.float64)}

    def series(self, msg, field):
        rec = self.msgs.get(msg) or self.msgs.get(f"{msg}[0]")
        if rec is None or field not in rec:
            return None
        return rec["t"], rec[field]


PILL_KIND = {"ok": "ok", "warn": "warn", "fail": "danger", "info": None, "na": None}


class _Loader(QObject):
    progress = Signal(float)
    done = Signal(object, str)


class LogsPage(QWidget):
    def __init__(self, link, status):
        super().__init__()
        self.link = link
        self.status = status
        self.data = None
        self._dl_cancel = None
        self._queue = []
        self._loader = _Loader()
        self._loader.progress.connect(self._load_progress)
        self._loader.done.connect(self._loaded)
        LOG_DIR.mkdir(parents=True, exist_ok=True)

        root = QVBoxLayout(self)
        root.setContentsMargins(24, 20, 24, 20)
        root.setSpacing(12)
        head = QHBoxLayout()
        head.addWidget(label("Logs", "H1"))
        head.addStretch()
        head.addWidget(button("Open log file…", None, self._open_file))
        root.addLayout(head)

        top = QSplitter(Qt.Vertical)
        top.setHandleWidth(10)

        # ---------- on-drone logs ----------
        dc = Card("On the flight controller")
        self.table = QTableWidget(0, 4)
        self.table.setHorizontalHeaderLabels(["#", "Date (UTC)", "Size", "Saved to"])
        self.table.verticalHeader().hide()
        self.table.setSelectionBehavior(QAbstractItemView.SelectRows)
        self.table.setEditTriggers(QAbstractItemView.NoEditTriggers)
        self.table.horizontalHeader().setSectionResizeMode(3, QHeaderView.Stretch)
        self.table.setMinimumHeight(110)
        dc.add(self.table, 1)
        self.dl_bar = QProgressBar()
        self.dl_bar.hide()
        dc.add(self.dl_bar)
        r = QHBoxLayout()
        r.addWidget(button("Refresh list", "ghost", self._refresh))
        r.addWidget(button("Download selected", "primary", self._download))
        self.cancel_btn = button("Cancel", "ghost", lambda: self._dl_cancel and self._dl_cancel.set())
        self.cancel_btn.hide()
        r.addWidget(self.cancel_btn)
        r.addStretch()
        r.addWidget(button("Erase all logs on drone", "danger", self._erase))
        dc.add(r)
        self.dc_hint = label("Connect and click Refresh. If the list stays empty, the FC has no log storage — "
                             "insert a microSD card (the earlier \"Logging\" warning).", "Faint", True)
        dc.add(self.dc_hint)
        top.addWidget(dc)

        # ---------- viewer ----------
        viewer = QWidget()
        vl = QHBoxLayout(viewer)
        vl.setContentsMargins(0, 0, 0, 0)
        vs = QSplitter(Qt.Horizontal)
        vs.setHandleWidth(10)
        side = Card("Plot")
        self.file_lbl = label("No log open", "Muted", True)
        side.add(self.file_lbl)
        self.load_bar = QProgressBar()
        self.load_bar.hide()
        side.add(self.load_bar)
        self.preset = QComboBox()
        self.preset.addItem("Choose a preset…", None)
        for k in PRESETS:
            self.preset.addItem(k, k)
        self.preset.currentIndexChanged.connect(self._apply_preset)
        side.add(self.preset)
        self.search = QLineEdit()
        self.search.setPlaceholderText("Filter fields… e.g. VIBE, BAT, RATE")
        self.search.textChanged.connect(self._filter_tree)
        side.add(self.search)
        self.tree = QTreeWidget()
        self.tree.setHeaderHidden(True)
        self.tree.itemChanged.connect(self._tree_changed)
        side.add(self.tree, 1)
        side.add(button("Clear plots", "ghost", self._clear_plots))
        side.setMinimumWidth(260)
        side.setMaximumWidth(340)
        vs.addWidget(side)
        right = QWidget()
        rl = QVBoxLayout(right)
        rl.setContentsMargins(0, 0, 0, 0)
        rl.setSpacing(8)
        tabs = QHBoxLayout()
        self.tab_an = button("Analysis", "primary", lambda: self._show_view(0))
        self.tab_tl = button("Timeline", "ghost", lambda: self._show_view(2))
        self.tab_pl = button("Plots", "ghost", lambda: self._show_view(1))
        tabs.addWidget(self.tab_an)
        tabs.addWidget(self.tab_tl)
        tabs.addWidget(self.tab_pl)
        tabs.addStretch()
        self.copy_btn = button("Copy report", "ghost", self._copy_report)
        tabs.addWidget(self.copy_btn)
        rl.addLayout(tabs)
        self.stack = QStackedWidget()
        self.an_scroll = QScrollArea()
        self.an_scroll.setWidgetResizable(True)
        self.an_body = QWidget()
        self.an_lay = QVBoxLayout(self.an_body)
        self.an_lay.setContentsMargins(0, 0, 8, 0)
        self.an_lay.setSpacing(8)
        self.an_lay.addWidget(label("Open or download a log to get an automatic health check: vibration, battery, "
                                    "motors, attitude, EKF, compass, GPS, RC link, errors and failsafes.",
                                    "Muted", True))
        self.an_lay.addStretch()
        self.an_scroll.setWidget(self.an_body)
        self.stack.addWidget(self.an_scroll)
        self.glw = pg.GraphicsLayoutWidget()
        self.glw.setBackground(plots.SURFACE)
        self.stack.addWidget(self.glw)
        self.timeline = TimelineView()
        self.stack.addWidget(self.timeline)
        rl.addWidget(self.stack, 1)
        vs.addWidget(right)
        vs.setStretchFactor(1, 1)
        vl.addWidget(vs)
        top.addWidget(viewer)
        top.setSizes([220, 600])
        root.addWidget(top, 1)
        self.events = label("", "Faint", True)
        root.addWidget(self.events)

        self.charts = []   # list of [(msg, field)]
        self._xh = []
        link.log_list.connect(self._got_list)
        link.log_progress.connect(self._dl_progress)
        link.log_saved.connect(self._dl_saved)

    # ---------- on-drone ----------
    def _refresh(self):
        if not self.link.state.connected:
            self.status("Not connected")
            return
        self.status("Requesting log list…")
        self.link.list_logs()

    def _got_list(self, logs):
        self.logs = logs
        self.table.setRowCount(len(logs))
        for i, lg in enumerate(logs):
            ts = time.strftime("%Y-%m-%d %H:%M", time.gmtime(lg["time_utc"])) if lg["time_utc"] else "—"
            path = LOG_DIR / f"log_{lg['id']}.bin"
            for c, txt in enumerate([str(lg["id"]), ts, f"{lg['size'] / 1e6:.2f} MB",
                                     str(path) if path.exists() else ""]):
                self.table.setItem(i, c, QTableWidgetItem(txt))
        self.status(f"{len(logs)} log(s) on the flight controller")
        self.dc_hint.setVisible(not logs)

    def _download(self):
        rows = sorted({i.row() for i in self.table.selectedIndexes()})
        if not rows:
            self.status("Select one or more logs first")
            return
        self._queue = [self.logs[r] for r in rows]
        self._next_download()

    def _next_download(self):
        if not self._queue:
            self.dl_bar.hide()
            self.cancel_btn.hide()
            return
        lg = self._queue.pop(0)
        self._dl_cancel = threading.Event()
        self.dl_bar.setMaximum(max(lg["size"], 1))
        self.dl_bar.setValue(0)
        self.dl_bar.show()
        self.cancel_btn.show()
        self.link.download_log(lg["id"], lg["size"], str(LOG_DIR / f"log_{lg['id']}.bin"), self._dl_cancel)

    def _dl_progress(self, log_id, got, total):
        self.dl_bar.setMaximum(max(total, 1))
        self.dl_bar.setValue(got)
        self.dl_bar.setFormat(f"Log {log_id}: {got / 1e6:.2f} / {total / 1e6:.2f} MB")

    def _dl_saved(self, log_id, path):
        if path:
            self.status(f"Saved log {log_id} → {path}")
            for r in range(self.table.rowCount()):
                if self.table.item(r, 0) and self.table.item(r, 0).text() == str(log_id):
                    self.table.setItem(r, 3, QTableWidgetItem(path))
            if not self._queue:
                self.open_log(path)
        else:
            self.status(f"Log {log_id} download incomplete or cancelled")
            self._queue = []
        self._next_download()

    def _erase(self):
        if QMessageBox.warning(self, "Erase all logs?", "Permanently delete every log stored on the flight "
                               "controller?", QMessageBox.Yes | QMessageBox.Cancel) == QMessageBox.Yes:
            self.link.erase_logs()
            self.table.setRowCount(0)
            self.status("Erase command sent")

    # ---------- viewer ----------
    def _open_file(self):
        path, _ = QFileDialog.getOpenFileName(self, "Open DataFlash log", str(LOG_DIR), "ArduPilot logs (*.bin *.BIN)")
        if path:
            self.open_log(path)

    def open_log(self, path):
        self.file_lbl.setText(f"Loading {Path(path).name}…")
        self.load_bar.setValue(0)
        self.load_bar.show()

        def work():
            try:
                d = LogData.load(path, lambda f: self._loader.progress.emit(f), self.link.firmware)
                try:
                    d.analysis = analyzer.analyze(d)
                except Exception as e:   # keep the plots usable even if the analyzer trips
                    d.analysis = analyzer.Report([analyzer.Finding("analyzer", "Analyzer", "na",
                                                                   f"Could not analyse this log: {e}")], {})
                self._loader.done.emit(d, path)
            except Exception as e:
                self._loader.done.emit(None, f"{path}: {e}")
        threading.Thread(target=work, daemon=True).start()

    def _load_progress(self, f):
        self.load_bar.setMaximum(100)
        self.load_bar.setValue(int(f * 100))

    def _loaded(self, data, path):
        self.load_bar.hide()
        if data is None:
            self.file_lbl.setText(f"Could not read log — {path}")
            return
        self.data = data
        self.data_name = Path(path).name
        dur = max((rec["t"][-1] for rec in data.msgs.values() if len(rec["t"])), default=0)
        self.file_lbl.setText(f"<b>{Path(path).name}</b><br>{dur / 60:.1f} min · {len(data.msgs)} message types")
        self.file_lbl.setTextFormat(Qt.RichText)
        self.tree.blockSignals(True)
        self.tree.clear()
        for key in sorted(data.msgs):
            rec = data.msgs[key]
            top = QTreeWidgetItem([f"{key}  ({len(rec['t'])})"])
            top.setFlags(Qt.ItemIsEnabled)
            for f in rec:
                if f == "t":
                    continue
                it = QTreeWidgetItem([f])
                it.setData(0, Qt.UserRole, (key, f))
                it.setFlags(Qt.ItemIsEnabled | Qt.ItemIsUserCheckable)
                it.setCheckState(0, Qt.Unchecked)
                top.addChild(it)
            self.tree.addTopLevelItem(top)
        self.tree.blockSignals(False)
        modes = ", ".join(f"{m} @{t:.0f}s" for t, m in data.modes[:12])
        errs = [x for _, x in data.texts if x.startswith("ERR")]
        self.events.setText(f"Flight modes: {modes or '—'}" + (f"   ·   {len(errs)} error event(s)" if errs else ""))
        self.charts = []
        self.preset.setCurrentIndex(self.preset.findData("Vibration") if "VIBE" in data.msgs else 0)
        self._render()
        self._show_analysis(data.analysis)
        self.timeline.show_log(data)
        self._show_view(0)
        if data.analysis:
            c = data.analysis.counts()
            self.status(f"{self.data_name}: {analyzer.LEVEL_TEXT[data.analysis.verdict]} — "
                        f"{c['fail']} fail, {c['warn']} warn")

    # ---------- analysis ----------
    def _show_view(self, i):
        self.stack.setCurrentIndex(i)
        set_kind(self.tab_an, "primary" if i == 0 else "ghost")
        set_kind(self.tab_pl, "primary" if i == 1 else "ghost")
        set_kind(self.tab_tl, "primary" if i == 2 else "ghost")
        self.copy_btn.setVisible(i == 0)

    def _show_analysis(self, rep):
        while self.an_lay.count():
            it = self.an_lay.takeAt(0)
            if it.widget():
                it.widget().deleteLater()
        if rep is None:
            self.an_lay.addStretch()
            return
        head = Card(None, spacing=6, margins=14)
        row = QHBoxLayout()
        row.addWidget(Pill(analyzer.LEVEL_TEXT[rep.verdict], PILL_KIND[rep.verdict]))
        c = rep.counts()
        row.addWidget(label(f"{c['fail']} fail · {c['warn']} warn · {c['ok']} ok", "H2"))
        row.addStretch()
        head.add(row)
        facts = label("<br>".join(f"<span style='color:{plots.MUTED}'>{html.escape(k)}:</span> {html.escape(v)}"
                                  for k, v in rep.facts.items()), None, True)
        facts.setTextFormat(Qt.RichText)
        head.add(facts)
        self.an_lay.addWidget(head)
        for f in sorted(rep.findings, key=lambda f: -analyzer.LEVELS.index(f.level)):
            card = Card(None, spacing=4, margins=12)
            top = QHBoxLayout()
            pill = Pill(analyzer.LEVEL_TEXT[f.level], PILL_KIND[f.level])
            pill.setFixedWidth(56)
            top.addWidget(pill)
            top.addWidget(label(f.title, "H2"))
            top.addStretch()
            if f.t is not None:
                top.addWidget(label(f"at {analyzer.fmt_t(f.t)}", "Faint"))
            charts = [ch for ch in (f.charts or []) if any(self.data.series(*k) is not None for k in ch)]
            if charts:
                top.addWidget(button("Plot", "ghost", lambda _=False, ch=charts, t=f.t: self._plot_finding(ch, t)))
            card.add(top)
            card.add(label(f.summary, None, True))
            if f.details:
                det = label("<br>".join("• " + html.escape(str(x)) for x in f.details), "Muted", True)
                det.setTextFormat(Qt.RichText)
                det.setTextInteractionFlags(Qt.TextSelectableByMouse)
                card.add(det)
            self.an_lay.addWidget(card)
        self.an_lay.addStretch()

    def _plot_finding(self, charts, t):
        self.preset.blockSignals(True)
        self.preset.setCurrentIndex(0)
        self.preset.blockSignals(False)
        self.charts = list(charts)
        self._render()
        self._show_view(1)
        if t is not None:
            first = self.glw.getItem(0, 0)
            if first is not None:
                first.setXRange(max(0, t - 20), t + 20, padding=0)

    def _copy_report(self):
        if self.data is None or self.data.analysis is None:
            self.status("Open a log first")
            return
        QApplication.clipboard().setText(self.data.analysis.to_markdown(getattr(self, "data_name", "")))
        self.status("Analysis report copied — paste it into the Claude tab or a forum post")

    def _filter_tree(self, text):
        t = text.lower().strip()
        for i in range(self.tree.topLevelItemCount()):
            top = self.tree.topLevelItem(i)
            show_any = False
            for j in range(top.childCount()):
                ch = top.child(j)
                ok = not t or t in top.text(0).lower() or t in ch.text(0).lower()
                ch.setHidden(not ok)
                show_any |= ok
            top.setHidden(not show_any)
            top.setExpanded(bool(t) and show_any)

    def _tree_changed(self, item, _col):
        key = item.data(0, Qt.UserRole)
        if not key:
            return
        if item.checkState(0) == Qt.Checked:
            if [key] not in self.charts:
                self.charts.append([key])
        else:
            self.charts = [c for c in self.charts if c != [key]]
        self._render()

    def _apply_preset(self, _i):
        name = self.preset.currentData()
        if not name or not self.data:
            return
        self.charts = [c for c in PRESETS[name] if any(self.data.series(*k) is not None for k in c)]
        if not self.charts:
            self.status(f"This log has no data for “{name}”")
        self._render()

    def _clear_plots(self):
        self.charts = []
        self.tree.blockSignals(True)
        for i in range(self.tree.topLevelItemCount()):
            top = self.tree.topLevelItem(i)
            for j in range(top.childCount()):
                top.child(j).setCheckState(0, Qt.Unchecked)
        self.tree.blockSignals(False)
        self._render()

    def _render(self):
        self.glw.clear()
        self._xh = []
        if not self.data:
            return
        first = None
        charts = self.charts[:MAX_PLOTS]
        for row, chart in enumerate(charts):
            p = self.glw.addPlot(row=row, col=0)
            names = [f"{m}.{f}" for m, f in chart]
            plots.style_plot(p, names[0] if len(names) == 1 else " vs ".join(f for _, f in chart),
                             chart[0][0])
            plots.legend(p, names)
            curves = []
            for i, (m, f) in enumerate(chart):   # colours in fixed slot order within each chart
                s = self.data.series(m, f)
                if s is None:
                    continue
                t, y = s
                if len(t) > 20000:   # decimate for speed; peaks kept by pyqtgraph's downsampling
                    p.setDownsampling(auto=True, mode="peak")
                    p.setClipToView(True)
                c = p.plot(t, y, pen=plots.pen(i), name=f"{m}.{f}")
                curves.append((f, c))
            for t, mname in self.data.modes:
                ln = pg.InfiniteLine(pos=t, angle=90, pen=pg.mkPen("#4A4A52", width=1, style=Qt.DashLine),
                                     label=mname if row == 0 else None,
                                     labelOpts=dict(position=0.95, color=plots.MUTED, fill=(11, 15, 20, 200)))
                p.addItem(ln, ignoreBounds=True)
            self._xh.append(plots.Crosshair(p, lambda cs=curves: cs, "{:.2f}"))
            if first is None:
                first = p
            else:
                p.setXLink(first)
            if row == len(charts) - 1:
                p.setLabel("bottom", "seconds since log start", color=plots.MUTED)
            else:
                p.getAxis("bottom").setStyle(showValues=False)
        if len(self.charts) > MAX_PLOTS:
            self.status(f"Showing the first {MAX_PLOTS} charts — untick fields to see others")
