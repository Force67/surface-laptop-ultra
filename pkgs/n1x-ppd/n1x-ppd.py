"""n1x-ppd: Windows' processor power management for the N1X, behind the
power-profiles-daemon D-Bus API (so KDE's power mode switch, powerprofilesctl
and n1x-thermald's Power Saver check work unchanged).

The values come from the Windows install on this machine: Microsoft's PPM
provisioning for the Surface Laptop Ultra (the Prov*SettingIndex values under
HKLM\\SYSTEM\\CurrentControlSet\\Control\\Power\\PowerSettings\\<processor>).
Windows splits the cores into two efficiency classes: class 0 are the
Cortex-A725 (2.8 GHz), class 1 the Cortex-X925 (4.0 GHz).

What Windows does and what this does instead:

  autonomous mode on     The firmware picks the clock from an energy/performance
                         preference (CPPC auto_select + EPP), not the OS.
                         Linux defaults to schedutil, which on this SoC costs
                         ~20 W at idle against ~10 W in autonomous mode.
  EPP per class          energy_performance_preference_val, Windows' 0-100
                         scaled to CPPC's 0-255.
  minimum processor      scaling_min_freq as a share of the class's maximum.
  state per class        (Linux let the A725 cores fall to 338 MHz.)
  heterogeneous policy   "Prefer performant processors" for normal threads,
  2 (prefer performant)  efficient cores for Eco/Utility QoS work. Linux packs
                         work onto the A725 cores (EAS). A utilization floor
                         just above the A725 capacity (uclamp_min) makes the
                         scheduler place a task on an X925 core without fixing
                         its clock; the autonomous firmware still picks that.
                         It is set on the tasks of the user session
                         (user.slice) except background.slice; children
                         inherit it, and a scan every few seconds catches the
                         rest. System services keep the default.

Profiles (efficiency class, performance class):
  performance   "Best performance" overlay: EPP 2/2, min state 50/50 %
  balanced      Balanced (Surface provisioning): EPP 30/45, min 46/42 %
  power-saver   Microsoft's "Power saver" plan: EPP 60/60, min 5/5 %, no
                preference for the X925 cores (the scheduler's own packing)

Not done: the 6 s "LowLatency" burst Windows runs on app launches (all cores
at 100 %), and the "Power saver" plan's 75 % cap on the X925 cores
(n1x-thermald owns scaling_max_freq; in Power Saver it lowers the SoC budget
to Windows' 42.5 W instead).

  n1x-ppd              run (root; systemd service)
  n1x-ppd --dry-run    no sysfs or scheduler writes; with N1X_PPD_BUS=session
                       it serves on the session bus (for testing as a user)
"""
import asyncio
import ctypes
import os
import signal
import sys

from dbus_fast import BusType, Message, MessageType, Variant
from dbus_fast.aio import MessageBus

CPU = "/sys/devices/system/cpu"
USER_CG = "/sys/fs/cgroup/user.slice"
SKIP_CG = "background.slice"
STATE = os.path.join(os.environ.get("STATE_DIRECTORY", "/var/lib/n1x-ppd"), "profile")
SCAN_PERIOD = 5.0  # s

PROFILES = {
    # (efficiency class, performance class)
    "power-saver": dict(epp=(60, 60), min=(5, 5), prefer_performant=False),
    "balanced": dict(epp=(30, 45), min=(46, 42), prefer_performant=True),
    "performance": dict(epp=(2, 2), min=(50, 50), prefer_performant=True),
}
ORDER = ["power-saver", "balanced", "performance"]
DEFAULT = "balanced"

NAMES = [
    ("org.freedesktop.UPower.PowerProfiles", "/org/freedesktop/UPower/PowerProfiles"),
    ("net.hadess.PowerProfiles", "/net/hadess/PowerProfiles"),
]
DRIVER = "n1x-ppd"
VERSION = "0.30"

DRY = "--dry-run" in sys.argv


def log(*a):
    print("n1x-ppd:", *a, flush=True)


def read(path):
    try:
        with open(path) as f:
            return f.read().strip()
    except OSError:
        return None


def write(path, val):
    if DRY:
        return
    try:
        with open(path, "w") as f:
            f.write(str(val))
    except OSError as e:
        log(f"write {path}={val}: {e}")


# --- CPUs -------------------------------------------------------------------


class Cpus:
    def __init__(self):
        cpus = sorted(int(d[3:]) for d in os.listdir(CPU) if d[3:].isdigit() and d.startswith("cpu"))
        self.cpus = [c for c in cpus if os.path.isdir(f"{CPU}/cpu{c}/cpufreq")]
        maxf = {c: int(read(f"{CPU}/cpu{c}/cpufreq/cpuinfo_max_freq")) for c in self.cpus}
        top = max(maxf.values())
        # Windows' efficiency classes: 1 = the fastest cores, 0 = the rest
        self.cls = {c: 1 if maxf[c] == top else 0 for c in self.cpus}
        self.maxf = maxf
        self.minf = {c: int(read(f"{CPU}/cpu{c}/cpufreq/cpuinfo_min_freq")) for c in self.cpus}
        self.epp0 = {c: read(f"{CPU}/cpu{c}/cpufreq/energy_performance_preference_val") for c in self.cpus}
        caps = [int(read(f"{CPU}/cpu{c}/cpu_capacity") or 0) for c in self.cpus if self.cls[c] == 0]
        # a task with a floor above every efficiency core's capacity doesn't
        # fit there, so the scheduler puts it on a performance core
        self.boost = min(1024, max(caps) + 1) if caps else 0
        log(f"{len(self.cpus)} CPUs, performance class {[c for c in self.cpus if self.cls[c]]}, "
            f"utilization floor {self.boost}")

    def apply(self, prof):
        p = PROFILES[prof]
        for c in self.cpus:
            k = self.cls[c]
            d = f"{CPU}/cpu{c}/cpufreq"
            write(f"{d}/auto_select", 1)
            write(f"{d}/energy_performance_preference_val", round(p["epp"][k] * 255 / 100))
            write(f"{d}/scaling_min_freq", max(self.minf[c], self.maxf[c] * p["min"][k] // 100))

    def restore(self):
        for c in self.cpus:
            d = f"{CPU}/cpu{c}/cpufreq"
            write(f"{d}/scaling_min_freq", self.minf[c])
            if self.epp0[c] is not None:
                write(f"{d}/energy_performance_preference_val", self.epp0[c])
            write(f"{d}/auto_select", 0)


# --- utilization floor (uclamp_min) for the user session ----------------------


class SchedAttr(ctypes.Structure):
    _fields_ = [("size", ctypes.c_uint32), ("policy", ctypes.c_uint32),
                ("flags", ctypes.c_uint64), ("nice", ctypes.c_int32),
                ("priority", ctypes.c_uint32), ("runtime", ctypes.c_uint64),
                ("deadline", ctypes.c_uint64), ("period", ctypes.c_uint64),
                ("util_min", ctypes.c_uint32), ("util_max", ctypes.c_uint32)]


SYS_SCHED_SETATTR, SYS_SCHED_GETATTR = 274, 275  # aarch64
SCHED_FLAG_KEEP_ALL = 0x08 | 0x10
SCHED_FLAG_UTIL_CLAMP_MIN = 0x20
libc = ctypes.CDLL(None, use_errno=True)


def get_util_min(tid):
    a = SchedAttr()
    if libc.syscall(SYS_SCHED_GETATTR, tid, ctypes.byref(a), ctypes.sizeof(a), 0) != 0:
        return None
    return a.util_min


def set_util_min(tid, value):
    if DRY:
        return True
    a = SchedAttr(size=ctypes.sizeof(SchedAttr),
                  flags=SCHED_FLAG_KEEP_ALL | SCHED_FLAG_UTIL_CLAMP_MIN, util_min=value)
    return libc.syscall(SYS_SCHED_SETATTR, tid, ctypes.byref(a), 0) == 0


def session_tids():
    for root, dirs, files in os.walk(USER_CG):
        dirs[:] = [d for d in dirs if d != SKIP_CG]
        if "cgroup.threads" not in files:
            continue
        try:
            with open(os.path.join(root, "cgroup.threads")) as f:
                tids = f.read().split()
        except OSError:
            continue
        for t in tids:
            yield int(t)


class Floor:
    """Raise the default utilization floor (0) of session tasks to `value`, or
    drop the ones this set back to 0. Values set by someone else stay."""

    def __init__(self, value):
        self.value = value
        self.on = False
        self.seen = set()

    def set(self, on):
        if on != self.on:
            self.on, self.seen = on, set()
            self.walk(on)

    def scan(self):
        # periodic: only new tasks, and only while the floor is on (once it is
        # off, nothing hands the value on any more)
        if self.on:
            self.walk(True)

    def walk(self, on):
        if not self.value:
            return
        want, have = (self.value, 0) if on else (0, self.value)
        tids = set()
        for t in session_tids():
            tids.add(t)
            if t not in self.seen and get_util_min(t) == have:
                set_util_min(t, want)
        self.seen = tids if on else set()


# --- profiles and holds ---------------------------------------------------------


class Daemon:
    def __init__(self, cpus, floor):
        self.cpus, self.floor = cpus, floor
        saved = read(STATE)
        self.selected = saved if saved in PROFILES else DEFAULT
        self.holds = {}  # cookie -> dict(profile, reason, app, sender)
        self.next_cookie = 1
        self.active = None
        self.bus = None

    def effective(self):
        held = {h["profile"] for h in self.holds.values()}
        # as power-profiles-daemon: a power-saver hold wins over performance
        for p in ("power-saver", "performance"):
            if p in held:
                return p
        return self.selected

    def update(self):
        prof = self.effective()
        if prof == self.active:
            return
        log(f"profile {prof}" + (f" (held, selected {self.selected})" if prof != self.selected else ""))
        self.active = prof
        self.cpus.apply(prof)
        self.floor.set(PROFILES[prof]["prefer_performant"])
        self.changed("ActiveProfile")

    def select(self, prof):
        self.selected = prof
        if not DRY:
            os.makedirs(os.path.dirname(STATE), exist_ok=True)
            with open(STATE, "w") as f:
                f.write(prof + "\n")
        # as power-profiles-daemon: choosing a profile releases all holds
        for cookie in list(self.holds):
            self.release(cookie)
        self.update()

    def hold(self, prof, reason, app, sender):
        cookie, self.next_cookie = self.next_cookie, self.next_cookie + 1
        self.holds[cookie] = dict(profile=prof, reason=reason, app=app, sender=sender)
        log(f"hold {cookie}: {prof} for {app} ({reason})")
        self.changed("ActiveProfileHolds")
        self.update()
        return cookie

    def release(self, cookie):
        if self.holds.pop(cookie, None) is None:
            return False
        log(f"release {cookie}")
        for name, path in NAMES:
            self.send(Message(message_type=MessageType.SIGNAL, path=path, interface=name,
                              member="ProfileReleased", signature="u", body=[cookie]))
        self.changed("ActiveProfileHolds")
        self.update()
        return True

    def gone(self, sender):
        for cookie in [c for c, h in self.holds.items() if h["sender"] == sender]:
            self.release(cookie)

    # --- D-Bus ---

    def props(self):
        return {
            "ActiveProfile": Variant("s", self.active or self.selected),
            "PerformanceInhibited": Variant("s", ""),
            "PerformanceDegraded": Variant("s", ""),
            "Profiles": Variant("aa{sv}", [
                {"Profile": Variant("s", p), "Driver": Variant("s", DRIVER),
                 "CpuDriver": Variant("s", DRIVER)} for p in ORDER]),
            "Actions": Variant("as", []),
            "ActiveProfileHolds": Variant("aa{sv}", [
                {"ApplicationId": Variant("s", h["app"]), "Profile": Variant("s", h["profile"]),
                 "Reason": Variant("s", h["reason"])} for h in self.holds.values()]),
            "Version": Variant("s", VERSION),
            "BatteryAware": Variant("b", False),
        }

    def send(self, msg):
        if self.bus:
            self.bus.send(msg)

    def changed(self, *names):
        props = self.props()
        for name, path in NAMES:
            self.send(Message(message_type=MessageType.SIGNAL, path=path,
                              interface="org.freedesktop.DBus.Properties", member="PropertiesChanged",
                              signature="sa{sv}as", body=[name, {n: props[n] for n in names}, []]))

    def handle(self, msg):
        if (msg.message_type == MessageType.SIGNAL and msg.member == "NameOwnerChanged"
                and msg.sender == "org.freedesktop.DBus"):
            name, _old, new = msg.body
            if not new:
                self.gone(name)
            return None
        if msg.message_type != MessageType.METHOD_CALL:
            return None
        ifaces = {path: name for name, path in NAMES}
        if msg.path not in ifaces or msg.interface == "org.freedesktop.DBus.Peer":
            return None
        iface = ifaces[msg.path]
        err = "org.freedesktop.DBus.Error"
        if msg.interface == "org.freedesktop.DBus.Introspectable" and msg.member == "Introspect":
            return Message.new_method_return(msg, "s", [introspect(iface)])
        if msg.interface == "org.freedesktop.DBus.Properties":
            if msg.body and msg.body[0] != iface:
                return Message.new_error(msg, f"{err}.UnknownInterface", msg.body[0])
            props = self.props()
            if msg.member == "GetAll":
                return Message.new_method_return(msg, "a{sv}", [props])
            if msg.member == "Get":
                if msg.body[1] not in props:
                    return Message.new_error(msg, f"{err}.UnknownProperty", msg.body[1])
                return Message.new_method_return(msg, "v", [props[msg.body[1]]])
            if msg.member == "Set":
                if msg.body[1] != "ActiveProfile":
                    return Message.new_error(msg, f"{err}.PropertyReadOnly", msg.body[1])
                prof = msg.body[2].value
                if prof not in PROFILES:
                    return Message.new_error(msg, f"{err}.InvalidArgs", f"unknown profile {prof!r}")
                self.select(prof)
                return Message.new_method_return(msg)
        if msg.interface in (iface, None):
            if msg.member == "HoldProfile":
                prof, reason, app = msg.body
                if prof not in ("performance", "power-saver"):
                    return Message.new_error(msg, f"{err}.InvalidArgs", "only performance and power-saver can be held")
                return Message.new_method_return(msg, "u", [self.hold(prof, reason, app, msg.sender)])
            if msg.member == "ReleaseProfile":
                if not self.release(msg.body[0]):
                    return Message.new_error(msg, f"{err}.InvalidArgs", f"no hold {msg.body[0]}")
                return Message.new_method_return(msg)
        return Message.new_error(msg, f"{err}.UnknownMethod", f"{msg.interface}.{msg.member}")


def introspect(iface):
    return f"""<!DOCTYPE node PUBLIC "-//freedesktop//DTD D-BUS Object Introspection 1.0//EN"
 "http://www.freedesktop.org/standards/dbus/1.0/introspect.dtd">
<node>
  <interface name="{iface}">
    <method name="HoldProfile">
      <arg name="profile" type="s" direction="in"/>
      <arg name="reason" type="s" direction="in"/>
      <arg name="application_id" type="s" direction="in"/>
      <arg name="cookie" type="u" direction="out"/>
    </method>
    <method name="ReleaseProfile"><arg name="cookie" type="u" direction="in"/></method>
    <signal name="ProfileReleased"><arg name="cookie" type="u"/></signal>
    <property name="ActiveProfile" type="s" access="readwrite"/>
    <property name="PerformanceInhibited" type="s" access="read"/>
    <property name="PerformanceDegraded" type="s" access="read"/>
    <property name="Profiles" type="aa{{sv}}" access="read"/>
    <property name="Actions" type="as" access="read"/>
    <property name="ActiveProfileHolds" type="aa{{sv}}" access="read"/>
    <property name="Version" type="s" access="read"/>
    <property name="BatteryAware" type="b" access="read"/>
  </interface>
  <interface name="org.freedesktop.DBus.Properties">
    <method name="Get"><arg type="s" direction="in"/><arg type="s" direction="in"/><arg type="v" direction="out"/></method>
    <method name="GetAll"><arg type="s" direction="in"/><arg type="a{{sv}}" direction="out"/></method>
    <method name="Set"><arg type="s" direction="in"/><arg type="s" direction="in"/><arg type="v" direction="in"/></method>
    <signal name="PropertiesChanged"><arg type="s"/><arg type="a{{sv}}"/><arg type="as"/></signal>
  </interface>
  <interface name="org.freedesktop.DBus.Introspectable">
    <method name="Introspect"><arg type="s" direction="out"/></method>
  </interface>
</node>"""


async def main():
    cpus = Cpus()
    d = Daemon(cpus, Floor(cpus.boost))
    d.update()

    session = os.environ.get("N1X_PPD_BUS") == "session"
    bus = await MessageBus(bus_type=BusType.SESSION if session else BusType.SYSTEM).connect()
    bus.add_message_handler(d.handle)
    d.bus = bus
    await bus.call(Message(destination="org.freedesktop.DBus", path="/org/freedesktop/DBus",
                           interface="org.freedesktop.DBus", member="AddMatch", signature="s",
                           body=["type='signal',sender='org.freedesktop.DBus',member='NameOwnerChanged'"]))
    for name, _ in NAMES:
        await bus.request_name(name)
    # clients that read the properties while the name had no owner (powerdevil
    # when the service restarts) only refresh on a change
    d.changed(*d.props())
    log(f"serving on the {'session' if session else 'system'} bus" + (" (dry run)" if DRY else ""))

    stop = asyncio.Event()
    loop = asyncio.get_running_loop()
    for s in (signal.SIGTERM, signal.SIGINT):
        loop.add_signal_handler(s, stop.set)
    while not stop.is_set():
        try:
            await asyncio.wait_for(stop.wait(), SCAN_PERIOD)
        except asyncio.TimeoutError:
            d.floor.scan()

    # leave the machine as the kernel defaults had it
    d.floor.set(False)
    cpus.restore()
    bus.disconnect()
    log("stopped, kernel defaults restored")


if __name__ == "__main__":
    asyncio.run(main())
