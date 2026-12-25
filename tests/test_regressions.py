"""Run with:  QT_QPA_PLATFORM=offscreen python -m unittest discover tests"""
import os
import struct
import tempfile
import unittest
from unittest import mock

os.environ.setdefault("QT_QPA_PLATFORM", "offscreen")

from PySide6.QtCore import QSettings  # noqa: E402
from PySide6.QtWidgets import QApplication, QMessageBox  # noqa: E402

QSettings.setPath(QSettings.NativeFormat, QSettings.UserScope, tempfile.mkdtemp())  # leave real settings alone
app = QApplication.instance() or QApplication([])

from flightdeck import firmware  # noqa: E402
from flightdeck.link import Link, VehicleState, mavlink, param_close, param_decode, param_encode  # noqa: E402
from flightdeck.pages import plan as plan_mod  # noqa: E402
from flightdeck.pages.params import fmt  # noqa: E402


def param_msg(name, value, ptype):
    return mavlink.MAVLink_param_value_message(name.encode(), value, ptype, 1, 0)


class Battery(unittest.TestCase):
    def cells(self, *volts):
        st = VehicleState()
        for v in volts:
            st.set_voltage(v)
        return st.cells

    def test_low_pack_is_not_a_smaller_full_one(self):
        self.assertEqual(self.cells(14.0), 4)
        self.assertEqual([self.cells(4.2 * n) for n in range(2, 9)], list(range(2, 9)))

    def test_count_holds_as_the_pack_sags_and_resets_when_unplugged(self):
        self.assertEqual(self.cells(25.2, 20.4), 6)
        self.assertEqual(self.cells(25.2, 0.0, 12.6), 3)


class Params(unittest.TestCase):
    def test_px4_integers(self):
        for ptype, v in ((6, 5), (6, -1), (6, 1000000), (2, -3), (3, 60000)):
            self.assertEqual(param_decode(param_encode(v, ptype), ptype), v)
        L = Link()
        L.detected = firmware.PX4
        raw = struct.unpack("<f", struct.pack("<i", 8))[0]
        L._handle(param_msg("COM_FLTMODE1", raw, 6))
        self.assertEqual(L.params["COM_FLTMODE1"], 8)

    def test_ardupilot_integers_are_untouched(self):
        L = Link()
        L._handle(param_msg("FLTMODE1", 5.0, 2))
        self.assertEqual(L.params["FLTMODE1"], 5)

    def test_small_change_is_not_taken_as_written(self):
        self.assertFalse(param_close(0.0036, 0.00365))
        self.assertTrue(param_close(struct.unpack("<f", struct.pack("<f", 0.00365))[0], 0.00365))

    def test_text_reads_back_exactly(self):
        for v in (0.1, 0.00365, 123456.7, 3.0, 1234567936.0):
            f32 = struct.unpack("<f", struct.pack("<f", v))[0]
            self.assertEqual(struct.pack("<f", float(fmt(f32))), struct.pack("<f", v))
        self.assertEqual((fmt(0.1), fmt(4.0), fmt(float("nan"))), ("0.1", "4", "nan"))


class Connection(unittest.TestCase):
    def test_new_connection_forgets_the_last_vehicle(self):
        L = Link()
        L.params["X"] = 1.0
        L.state.home_lat = L.state.lat = 12.0
        with mock.patch.object(L, "_run"):
            L.connect_to("none", 57600)
        self.assertEqual((L.params, L.state.home_lat, L.state.lat), ({}, None, None))

    def test_reason_a_port_will_not_open_stays_visible(self):
        L, seen = Link(), []
        L.connection_changed.connect(lambda ok, m: seen.append(m))

        def wait(_t):
            L._stop.set()
        with mock.patch.object(L, "_open", side_effect=OSError("Permission denied")), \
                mock.patch.object(L._stop, "wait", wait):
            L._run("/dev/x", 57600)
        self.assertIn("Permission denied", seen[-1])


class Pages(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        from flightdeck.app import MainWindow
        cls.w = MainWindow()
        cls.L = cls.w.link

    def setUp(self):
        self.L.params.clear()
        self.L.state.connected = True

    def tearDown(self):
        self.L.state.connected = False

    def test_mission_survives_read_and_write(self):
        items = [dict(cmd=16, frame=0, lat=1.0, lon=2.0, alt=900.0, p1=0, p2=0, p3=0, p4=0),
                 dict(cmd=22, frame=3, lat=0.0, lon=0.0, alt=10.0, p1=0, p2=0, p3=0, p4=0),
                 dict(cmd=178, frame=3, lat=0.0, lon=0.0, alt=0.0, p1=1, p2=7, p3=-1, p4=0),
                 dict(cmd=16, frame=0, lat=1.1, lon=2.1, alt=930.0, p1=0, p2=2, p3=0, p4=90),
                 dict(cmd=20, frame=3, lat=0.0, lon=0.0, alt=0.0, p1=0, p2=0, p3=0, p4=0)]
        plan = self.w.plan
        plan._downloaded(items)
        self.assertEqual(plan._mission_items()[1:], items[1:])
        self.assertEqual(plan.table.cellWidget(1, 1).currentText(), "Command 178")
        path = os.path.join(tempfile.mkdtemp(), "m.waypoints")
        with mock.patch("flightdeck.pages.plan.QFileDialog") as d:
            d.getSaveFileName.return_value = d.getOpenFileName.return_value = (path, "")
            plan._save_file()
            plan._load_file()
        self.assertEqual(plan._mission_items()[1:], items[1:])

    def test_items_without_a_position(self):
        """ArduPilot returns these with frame 0 (sea level) and altitude 0."""
        plan = self.w.plan
        speed = dict(cmd=178, frame=0, lat=0.0, lon=0.0, alt=0.0, p1=1, p2=7, p3=-1, p4=0)
        wp = dict(cmd=16, frame=3, lat=1.1, lon=2.1, alt=30.0, p1=0, p2=0, p3=0, p4=0)
        plan._downloaded([wp, speed, wp])
        takeoff = plan._mission_items()[1]
        self.assertEqual((takeoff["cmd"], takeoff["alt"], takeoff["frame"]), (22, 30.0, 3))
        self.assertIsNone(plan_mod.alt_note(plan.wps[0]))
        plan._cmd_changed(0, "Waypoint")
        self.assertEqual((plan.wps[0]["frame"], plan.wps[0]["p2"]), (plan_mod.REL_FRAME, 0))

    def test_modes_not_written_before_parameters_load(self):
        with mock.patch.object(self.L, "write_params") as wr, mock.patch.object(QMessageBox, "warning"):
            self.w.setup._write_modes()
            self.w.setup._write_frame()
        wr.assert_not_called()

    def test_failsafe_form_writes_only_what_changed(self):
        s = self.w.setup
        self.L.params.update({"BATT_FS_LOW_ACT": 99.0, "BATT_CAPACITY": 40000.0, "BATT_LOW_VOLT": 14.0123,
                              "BATT_CRT_VOLT": 13.2})
        s.reload_params()
        with mock.patch.object(self.L, "write_params") as wr:
            s._write_fs()
            wr.assert_not_called()
            s.fs_widgets["BATT_CRT_VOLT"].setValue(13.6)
            s._write_fs()
        self.assertEqual(wr.call_args.args[0], {"BATT_CRT_VOLT": 13.6})

    def test_repeated_compass_reports_show_once(self):
        s = self.w.setup
        for _ in range(3):
            s._mag_report(0, 4, 5.0)
            s._mag_report(1, 5, 50.0)
        self.assertEqual(s.mag_result.text().count("Compass"), 2)

    def test_no_reboot_after_a_failed_write(self):
        s = self.w.setup
        with mock.patch.object(self.L, "reboot") as rb:
            s._reboot_after_write = True
            s._job_status("setup", "Wrote 1/2 parameters · failed: FRAME_TYPE")
            rb.assert_not_called()
            s._reboot_after_write = True
            s._job_status("setup", "Wrote 2/2 parameters")
            rb.assert_called_once()


if __name__ == "__main__":
    unittest.main()
