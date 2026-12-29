/*
 * SPDX-License-Identifier: GPL-2.0-or-later
 * SPDX-FileCopyrightText: 2026 Orbylis Desktop Project
 */

/* The Bluetooth page against a stand-in BlueZ on a private bus that plays the system bus */

[CCode (cname = "g_assert_cmpint", cheader_filename = "glib.h")]
extern void assert_cmpint64 (int64 n1, CompareOperator cmp, int64 n2);

const string DEVICE_IFACE = "org.bluez.Device1";
const string ADAPTER_IFACE = "org.bluez.Adapter1";
const string HCI = "/org/bluez/hci0";
const string HEADSET = "/org/bluez/hci0/headset";
const string PAD = "/org/bluez/hci0/pad";
const string PHONE = "/org/bluez/hci0/phone";

/* path -> interface -> properties; the filter runs on GDBus's thread */
HashTable<string, HashTable<string, HashTable<string, Variant>>> objects;
GenericArray<string> calls;
HashTable<string, bool> failing;
Mutex mutex;
DBusConnection bluez;

Variant properties_of (HashTable<string, Variant> properties) {
    var dict = new VariantBuilder (VariantType.VARDICT);
    properties.foreach ((name, value) => dict.add ("{sv}", name, value));
    return dict.end ();
}

Variant interfaces_of (HashTable<string, HashTable<string, Variant>> interfaces) {
    var dict = new VariantBuilder (new VariantType ("a{sa{sv}}"));
    interfaces.foreach ((name, properties) => dict.add ("{s@a{sv}}", name, properties_of (properties)));
    return dict.end ();
}

void emit (string path, string iface, string member, Variant parameters) {
    try {
        bluez.emit_signal (null, path, iface, member, parameters);
    } catch (Error e) {
        error ("%s", e.message);
    }
}

/* Changes a property as BlueZ would, telling whoever watches */
void change (string path, string iface, string name, Variant value) {
    mutex.lock ();
    objects[path][iface][name] = value;
    mutex.unlock ();
    var changed = new VariantBuilder (VariantType.VARDICT);
    changed.add ("{sv}", name, value);
    emit (path, "org.freedesktop.DBus.Properties", "PropertiesChanged",
          new Variant ("(s@a{sv}^as)", iface, changed.end (), new string[0]));
}

DBusMessage? answer (DBusConnection connection, owned DBusMessage message, bool incoming) {
    if (!incoming || message.get_message_type () != DBusMessageType.METHOD_CALL) {
        return message;
    }

    var member = message.get_member ();
    var path = message.get_path ();
    var body = message.get_body ();
    var reply = new DBusMessage.method_reply (message);

    if (member == "GetManagedObjects") {
        var all = new VariantBuilder (new VariantType ("a{oa{sa{sv}}}"));
        mutex.lock ();
        objects.foreach ((object, interfaces) => all.add ("{o@a{sa{sv}}}", object, interfaces_of (interfaces)));
        mutex.unlock ();
        reply.set_body (new Variant.tuple ({ all.end () }));
    } else if (member == "GetAll" || member == "Get") {
        var iface = body.get_child_value (0).get_string ();
        mutex.lock ();
        var properties = objects.contains (path) ? objects[path][iface] : null;
        if (member == "GetAll" && properties != null) {
            reply.set_body (new Variant.tuple ({ properties_of (properties) }));
        } else if (properties != null && properties.contains (body.get_child_value (1).get_string ())) {
            reply.set_body (new Variant ("(v)", properties[body.get_child_value (1).get_string ()]));
        } else {
            reply = new DBusMessage.method_error_literal (message, "org.freedesktop.DBus.Error.InvalidArgs",
                                                          "No such property");
        }

        mutex.unlock ();
    } else if (member == "Set") {
        var iface = body.get_child_value (0).get_string ();
        change (path, iface, body.get_child_value (1).get_string (), body.get_child_value (2).get_variant ());
    } else {
        var call = "%s %s".printf (member, path);
        mutex.lock ();
        calls.add (call);
        if (failing.contains (member)) {
            reply = new DBusMessage.method_error_literal (message, "org.bluez.Error.Failed", "It did not work");
        }

        mutex.unlock ();
    }

    try {
        connection.send_message (reply, DBusSendMessageFlags.NONE, null);
    } catch (Error e) {
        error ("%s", e.message);
    }

    return null;
}

void add_object (string path, string iface, HashTable<string, Variant> properties) {
    var interfaces = new HashTable<string, HashTable<string, Variant>> (str_hash, str_equal);
    interfaces[iface] = properties;
    mutex.lock ();
    objects[path] = interfaces;
    mutex.unlock ();
}

HashTable<string, Variant> device (string name, string icon, bool paired, bool connected) {
    var properties = new HashTable<string, Variant> (str_hash, str_equal);
    properties["Name"] = name;
    properties["Icon"] = icon;
    properties["Address"] = "00:11:22:33:44:55";
    properties["Adapter"] = new Variant.object_path (HCI);
    properties["Paired"] = paired;
    properties["Connected"] = connected;
    properties["Trusted"] = false;
    return properties;
}

bool called (string call) {
    mutex.lock ();
    var found = false;
    foreach (unowned var made in calls.data) {
        found = found || made == call;
    }

    mutex.unlock ();
    return found;
}

delegate bool Condition ();

void wait_for (Condition condition) {
    var deadline = get_monotonic_time () + 3 * TimeSpan.SECOND;
    while (!condition ()) {
        assert_cmpint64 (get_monotonic_time (), CompareOperator.LT, deadline);
        MainContext.default ().iteration (false);
        Thread.usleep (2000);
    }
}

void collect (Gtk.Widget widget, Type type, GenericArray<Gtk.Widget> found) {
    if (widget.get_type ().is_a (type)) {
        found.add (widget);
    }

    for (var child = widget.get_first_child (); child != null; child = child.get_next_sibling ()) {
        collect (child, type, found);
    }
}

GenericArray<Gtk.Widget> all (Gtk.Widget root, Type type) {
    var found = new GenericArray<Gtk.Widget> ();
    collect (root, type, found);
    return found;
}

bool shows (Gtk.Widget root, string text) {
    var labels = all (root, typeof (Gtk.Label));
    foreach (unowned var label in labels.data) {
        if (((Gtk.Label) label).label == text) {
            return true;
        }
    }

    return false;
}

Gtk.Button? button (Gtk.Widget root, string label_or_tooltip) {
    var buttons = all (root, typeof (Gtk.Button));
    foreach (unowned var widget in buttons.data) {
        var candidate = (Gtk.Button) widget;
        if (candidate.label == label_or_tooltip || candidate.tooltip_text == label_or_tooltip) {
            return candidate;
        }
    }

    return null;
}

/* The rows of the paired list (0) or the nearby one (1), in the order shown */
GenericArray<Gtk.Widget> rows (Gtk.Widget view, int list) {
    var lists = all (view, typeof (Gtk.ListBox));
    var found = new GenericArray<Gtk.Widget> ();
    collect (lists[list], typeof (Bluetooth.DeviceRow), found);
    return found;
}

Bluetooth.DeviceRow row_for (Gtk.Widget view, int list, string name) {
    var found = rows (view, list);
    foreach (unowned var row in found.data) {
        if (((Bluetooth.DeviceRow) row).device.name == name) {
            return (Bluetooth.DeviceRow) row;
        }
    }

    error ("No row for %s", name);
}

Bluetooth.Plug plug;
Bluetooth.MainView view;
Gtk.Window window;
/* The page's own connection to the system bus, held so that it stays the same one */
DBusConnection app_bus;

/* BlueZ as it was at first: its three devices anew, the adapter powered and neither seen nor looking */
void reset_bluez () {
    var manager = Bluetooth.Services.ObjectManager.get_default ();
    wait_for (() => manager.retrieve_finished);

    var devices = new GenericArray<string> ();
    mutex.lock ();
    objects.foreach ((path, interfaces) => {
        if (interfaces.contains (DEVICE_IFACE)) {
            devices.add (path);
        }
    });
    foreach (unowned var path in devices.data) {
        objects.remove (path);
    }

    mutex.unlock ();
    foreach (unowned var path in devices.data) {
        emit ("/", "org.freedesktop.DBus.ObjectManager", "InterfacesRemoved",
              new Variant ("(o^as)", path, new string[] { DEVICE_IFACE }));
    }

    wait_for (() => manager.get_devices ().size == 0);

    change (HCI, ADAPTER_IFACE, "Powered", true);
    change (HCI, ADAPTER_IFACE, "Discoverable", false);
    change (HCI, ADAPTER_IFACE, "Discovering", false);
    add_object (HEADSET, DEVICE_IFACE, device ("Headset", "audio-headset", true, true));
    add_object (PAD, DEVICE_IFACE, device ("Controller", "input-gaming", true, false));
    add_object (PHONE, DEVICE_IFACE, device ("Phone", "phone", false, false));
    foreach (unowned var path in new string[] { HEADSET, PAD, PHONE }) {
        emit ("/", "org.freedesktop.DBus.ObjectManager", "InterfacesAdded",
              new Variant ("(o@a{sa{sv}})", path, interfaces_of (objects[path])));
    }

    wait_for (() => manager.get_devices ().size == 3 && manager.is_powered);
}

/* Each case gets the page anew */
void set_up (void* fixture) {
    reset_bluez ();
    mutex.lock ();
    calls.remove_range (0, calls.length);
    failing.remove_all ();
    mutex.unlock ();

    plug = new Bluetooth.Plug ();
    window = new Gtk.Window () { child = plug.get_widget () };
    view = (Bluetooth.MainView) all (window, typeof (Bluetooth.MainView))[0];
    window.present ();
    wait_for (() => rows (view, 0).length == 2 && rows (view, 1).length == 1);
}

void tear_down (void* fixture) {
    /* Leaving the page stops discovery and unregisters the agent */
    plug.hidden ();
    settle ();
    var toplevels = Gtk.Window.list_toplevels ();
    foreach (unowned var toplevel in toplevels) {
        ((Gtk.Window) toplevel).destroy ();
    }

    view = null;
    window = null;
    plug = null;
    settle ();
}

void test_lists () {
    var manager = Bluetooth.Services.ObjectManager.get_default ();
    wait_for (() => manager.retrieve_finished && rows (view, 0).length == 2);
    assert_true (plug.can_show);
    assert_cmpstr (manager.get_name (), CompareOperator.EQ, "My Computer");

    /* Paired devices apart from the rest, connected ones first */
    var paired = rows (view, 0);
    assert_cmpstr (((Bluetooth.DeviceRow) paired[0]).device.name, CompareOperator.EQ, "Headset");
    assert_cmpstr (((Bluetooth.DeviceRow) paired[1]).device.name, CompareOperator.EQ, "Controller");
    assert_cmpint (rows (view, 1).length, CompareOperator.EQ, 1);

    var headset = row_for (view, 0, "Headset");
    assert_true (shows (headset, "Connected"));
    assert_nonnull (button (headset, "Disconnect"));
    var settings = (Gtk.LinkButton) all (headset, typeof (Gtk.LinkButton))[0];
    assert_true (settings.visible);
    assert_cmpstr (settings.uri, CompareOperator.EQ, "settings://sound");

    var pad = row_for (view, 0, "Controller");
    assert_true (shows (pad, "Press a button on it to connect"));
    assert_nonnull (button (pad, "Connect"));
    assert_true (shows (row_for (view, 1, "Phone"), "Available"));
}

void test_connect_and_forget () {
    var headset = row_for (view, 0, "Headset");
    button (headset, "Disconnect").clicked ();
    assert_true (shows (headset, "Disconnecting…"));
    wait_for (() => called ("Disconnect " + HEADSET));
    change (HEADSET, DEVICE_IFACE, "Connected", false);
    wait_for (() => shows (headset, "Not Connected"));

    failing["Connect"] = true;
    Test.expect_message ("org.orbylis.settings.bluetooth", LogLevelFlags.LEVEL_CRITICAL, "*It did not work*");
    button (headset, "Connect").clicked ();
    wait_for (() => shows (headset, "Unable to Connect"));
    Test.assert_expected_messages ();
    failing.remove ("Connect");

    button (headset, "Forget this device").clicked ();
    assert_true (called ("RemoveDevice " + HCI));
}

void test_pairing () {
    var phone = row_for (view, 1, "Phone");
    button (phone, "Pair").clicked ();
    assert_true (shows (phone, "Pairing…"));
    wait_for (() => called ("Pair " + PHONE));
    change (PHONE, DEVICE_IFACE, "Paired", true);
    /* It moves to the paired list and is connected to straight away */
    wait_for (() => rows (view, 1).length == 0 && rows (view, 0).length == 3 && called ("Connect " + PHONE));

    change (PHONE, DEVICE_IFACE, "Paired", false);
    wait_for (() => rows (view, 1).length == 1);
}

void test_devices_come_and_go () {
    var path = HCI + "/mouse";
    add_object (path, DEVICE_IFACE, device ("Mouse", "input-mouse", false, false));
    emit ("/", "org.freedesktop.DBus.ObjectManager", "InterfacesAdded",
          new Variant ("(o@a{sa{sv}})", path, interfaces_of (objects[path])));
    wait_for (() => rows (view, 1).length == 2);
    assert_cmpstr (((Bluetooth.DeviceRow) rows (view, 1)[0]).device.name, CompareOperator.EQ, "Mouse");

    mutex.lock ();
    objects.remove (path);
    mutex.unlock ();
    emit ("/", "org.freedesktop.DBus.ObjectManager", "InterfacesRemoved",
          new Variant ("(o^as)", path, new string[] { DEVICE_IFACE }));
    wait_for (() => rows (view, 1).length == 1);
}

/* BlueZ can find a device before it knows what it is called; it is listed once it does */
void test_named_after_discovery () {
    var quiet = HCI + "/quiet";
    var busy = HCI + "/busy";
    foreach (unowned var path in new string[] { quiet, busy }) {
        var properties = device ("", "", false, false);
        properties.remove ("Name");
        properties.remove ("Icon");
        add_object (path, DEVICE_IFACE, properties);
        emit ("/", "org.freedesktop.DBus.ObjectManager", "InterfacesAdded",
              new Variant ("(o@a{sa{sv}})", path, interfaces_of (objects[path])));
    }

    var manager = Bluetooth.Services.ObjectManager.get_default ();
    wait_for (() => manager.get_devices ().size == 5);
    assert_cmpint (rows (view, 1).length, CompareOperator.EQ, 1);

    change (quiet, DEVICE_IFACE, "Name", "Speaker");
    wait_for (() => rows (view, 1).length == 2);
    assert_nonnull (row_for (view, 1, "Speaker"));

    /* The name can come in one signal with other news */
    var changed = new VariantBuilder (VariantType.VARDICT);
    changed.add ("{sv}", "Connected", new Variant.boolean (false));
    changed.add ("{sv}", "Name", new Variant.string ("Keyboard"));
    mutex.lock ();
    objects[busy][DEVICE_IFACE]["Name"] = "Keyboard";
    mutex.unlock ();
    emit (busy, "org.freedesktop.DBus.Properties", "PropertiesChanged",
          new Variant ("(s@a{sv}^as)", DEVICE_IFACE, changed.end (), new string[0]));
    wait_for (() => rows (view, 1).length == 3);
    /* In order of name */
    assert_cmpstr (((Bluetooth.DeviceRow) rows (view, 1)[0]).device.name, CompareOperator.EQ, "Keyboard");
}

/* A row taken off a list is freed, so it no longer acts on what its device and the adapter report */
void test_rows_are_freed () {
    var row = row_for (view, 1, "Phone");
    var freed = false;
    row.weak_ref (() => freed = true);
    row = null;

    mutex.lock ();
    objects.remove (PHONE);
    mutex.unlock ();
    emit ("/", "org.freedesktop.DBus.ObjectManager", "InterfacesRemoved",
          new Variant ("(o^as)", PHONE, new string[] { DEVICE_IFACE }));
    wait_for (() => rows (view, 1).length == 0 && freed);
}

void test_adapter_state () {
    var manager = Bluetooth.Services.ObjectManager.get_default ();
    plug.shown ();
    wait_for (() => called ("StartDiscovery " + HCI) && called ("RegisterAgent /org/bluez"));
    assert_true (called ("RequestDefaultAgent /org/bluez") || manager.is_powered);
    wait_for (() => view.description.contains ("Now discoverable as \"My Computer\""));

    change (HCI, ADAPTER_IFACE, "Discovering", true);
    view.status_switch.active = false;
    wait_for (() => view.description == "Not discoverable while Bluetooth is powered off");
    wait_for (() => called ("StopDiscovery " + HCI));
    assert_cmpstr (((ThemedIcon) view.icon).names[0], CompareOperator.EQ, "bluetooth-disabled");
    wait_for (() => !row_for (view, 0, "Headset").sensitive);

    view.status_switch.active = true;
    wait_for (() => manager.is_powered && row_for (view, 0, "Headset").sensitive);

    plug.hidden ();
    assert_false (manager.discoverable);
}

PairDialog? dialog () {
    var windows = Gtk.Window.get_toplevels ();
    for (uint i = 0; i < windows.get_n_items (); i++) {
        var window = windows.get_item (i) as PairDialog;
        if (window != null && window.visible) {
            return window;
        }
    }

    return null;
}

/* What BlueZ hears back from the agent the page registered: "" or the error */
string? outcome;

void ask (string method, Variant parameters) {
    outcome = null;
    bluez.call.begin (app_bus.unique_name, "/org/bluez/agent/elementary", "org.bluez.Agent1", method, parameters, null,
                      DBusCallFlags.NONE, -1, null, (object, result) => {
        try {
            bluez.call.end (result);
            outcome = "";
        } catch (Error e) {
            outcome = e.message;
        }
    });
}

PairDialog asked () {
    wait_for (() => dialog () != null);
    return dialog ();
}

void answered () {
    wait_for (() => outcome != null);
}

/* Runs whatever a change just sent sets off */
void settle () {
    var until = get_monotonic_time () + TimeSpan.SECOND / 5;
    while (get_monotonic_time () < until) {
        MainContext.default ().iteration (false);
        Thread.usleep (2000);
    }
}

void test_agent () {
    /* Showing the page registers the agent */
    plug.shown ();
    wait_for (() => called ("RegisterAgent /org/bluez"));

    var headset = new Variant.object_path (HEADSET);
    var phone = new Variant.object_path (PHONE);

    ask ("RequestConfirmation", new Variant ("(@ou)", headset, 123456));
    var confirm = asked ();
    assert_cmpstr (confirm.passkey, CompareOperator.EQ, "123456");
    assert_true (shows (confirm, "123456"));
    assert_true (confirm.secondary_text.contains ("Headset"));
    var responses = 0;
    confirm.response.connect (() => responses++);
    confirm.response (Gtk.ResponseType.ACCEPT);
    answered ();
    assert_cmpstr (outcome, CompareOperator.EQ, "");

    /* An answered dialog no longer listens to its device, and goes away */
    change (HEADSET, DEVICE_IFACE, "Paired", true);
    settle ();
    assert_cmpint (responses, CompareOperator.EQ, 1);
    var gone = WeakRef (confirm);
    confirm = null;
    assert_null (gone.get ());

    ask ("RequestAuthorization", new Variant ("(@o)", headset));
    asked ().response (Gtk.ResponseType.CANCEL);
    answered ();
    assert_true (outcome.contains ("org.bluez.Error.Rejected"));

    /* BlueZ giving up takes the dialog away */
    ask ("DisplayPasskey", new Variant ("(@ouq)", headset, 42, 0));
    assert_cmpstr (asked ().passkey, CompareOperator.EQ, "42");
    bluez.call.begin (app_bus.unique_name, "/org/bluez/agent/elementary", "org.bluez.Agent1", "Cancel", null, null,
                      DBusCallFlags.NONE, -1, null);
    wait_for (() => dialog () == null);
    answered ();
    assert_true (outcome.contains ("org.bluez.Error.Canceled"));

    /* A code to type closes by itself once the other end has paired */
    ask ("DisplayPinCode", new Variant ("(@os)", phone, "0000"));
    assert_true (shows (asked (), "0000"));
    change (PHONE, DEVICE_IFACE, "Paired", true);
    answered ();
    assert_cmpstr (outcome, CompareOperator.EQ, "");
    assert_null (dialog ());

    /* Giving up on a request that was already answered does nothing */
    bluez.call.begin (app_bus.unique_name, "/org/bluez/agent/elementary", "org.bluez.Agent1", "Cancel", null, null,
                      DBusCallFlags.NONE, -1, null);
    settle ();

    /* Services are only for paired devices, which become trusted */
    var stranger = HCI + "/stranger";
    add_object (stranger, DEVICE_IFACE, device ("Stranger", "phone", false, false));
    ask ("AuthorizeService", new Variant ("(os)", stranger, "audio"));
    answered ();
    assert_true (outcome.contains ("org.bluez.Error.Rejected"));

    ask ("AuthorizeService", new Variant ("(os)", PAD, "audio"));
    answered ();
    assert_cmpstr (outcome, CompareOperator.EQ, "");
    mutex.lock ();
    assert_true (objects[PAD][DEVICE_IFACE]["Trusted"].get_boolean ());
    mutex.unlock ();
}

/* Losing the bus takes the agent's name with it. Runs last: the page's connection stays closed */
void test_agent_loses_the_bus () {
    var manager = Bluetooth.Services.ObjectManager.get_default ();
    wait_for (() => manager.retrieve_finished);
    mutex.lock ();
    calls.remove_range (0, calls.length);
    mutex.unlock ();
    manager.register_agent.begin (null);
    wait_for (() => called ("RegisterAgent /org/bluez"));

    app_bus.exit_on_close = false;
    try {
        app_bus.close_sync ();
    } catch (Error e) {
        error ("%s", e.message);
    }

    settle ();
}

/* Kept for the whole process and only stopped: disposing of a TestDBus waits half a minute for the shared
 * connections */
TestDBus bus;

int main (string[] args) {
    Test.init (ref args);
    Log.set_always_fatal (LogLevelFlags.LEVEL_ERROR | LogLevelFlags.LEVEL_CRITICAL);

    if (Environment.find_program_in_path ("dbus-daemon") == null) {
        return 77;
    }

    /* A bus of the test's own, up before anything can reach for the real ones. It forgets the display, so keep that */
    var x11 = Environment.get_variable ("DISPLAY");
    var wayland = Environment.get_variable ("WAYLAND_DISPLAY");
    bus = new TestDBus (TestDBusFlags.NONE);
    bus.add_service_dir ("/usr/share/dbus-1/services"); // as any session bus has
    bus.up ();
    var address = bus.get_bus_address ();
    /* It plays the system bus too */
    Environment.set_variable ("DBUS_SYSTEM_BUS_ADDRESS", address, true);
    if (x11 != null) {
        Environment.set_variable ("DISPLAY", x11, true);
    }

    if (wayland != null) {
        Environment.set_variable ("WAYLAND_DISPLAY", wayland, true);
    }

    objects = new HashTable<string, HashTable<string, HashTable<string, Variant>>> (str_hash, str_equal);
    calls = new GenericArray<string> ();
    failing = new HashTable<string, bool> (str_hash, str_equal);
    add_object ("/org/bluez", "org.bluez.AgentManager1", new HashTable<string, Variant> (str_hash, str_equal));
    var adapter = new HashTable<string, Variant> (str_hash, str_equal);
    adapter["Name"] = "My Computer";
    adapter["Powered"] = true;
    adapter["Discoverable"] = false;
    adapter["Discovering"] = false;
    add_object (HCI, ADAPTER_IFACE, adapter);
    add_object (HEADSET, DEVICE_IFACE, device ("Headset", "audio-headset", true, true));
    add_object (PAD, DEVICE_IFACE, device ("Controller", "input-gaming", true, false));
    add_object (PHONE, DEVICE_IFACE, device ("Phone", "phone", false, false));

    try {
        bluez = new DBusConnection.for_address_sync (address,
            DBusConnectionFlags.AUTHENTICATION_CLIENT | DBusConnectionFlags.MESSAGE_BUS_CONNECTION);
        bluez.add_filter (answer);
        bluez.call_sync ("org.freedesktop.DBus", "/org/freedesktop/DBus", "org.freedesktop.DBus", "RequestName",
                         new Variant ("(su)", "org.bluez", 0), null, DBusCallFlags.NONE, -1);
    } catch (Error e) {
        error ("%s", e.message);
    }

    if (!Gtk.init_check ()) {
        bus.stop ();
        return 77;
    }

    try {
        app_bus = Bus.get_sync (BusType.SYSTEM);
    } catch (Error e) {
        error ("%s", e.message);
    }

    var application = new Application (null, ApplicationFlags.NON_UNIQUE);

    var suite = new TestSuite ("bluetooth");
    suite.add (new TestCase ("lists", set_up, (fixture) => test_lists (), tear_down));
    suite.add (new TestCase ("connect-and-forget", set_up, (fixture) => test_connect_and_forget (), tear_down));
    suite.add (new TestCase ("pairing", set_up, (fixture) => test_pairing (), tear_down));
    suite.add (new TestCase ("devices-come-and-go", set_up, (fixture) => test_devices_come_and_go (), tear_down));
    suite.add (new TestCase ("named-after-discovery", set_up, (fixture) => test_named_after_discovery (), tear_down));
    suite.add (new TestCase ("rows-are-freed", set_up, (fixture) => test_rows_are_freed (), tear_down));
    suite.add (new TestCase ("adapter", set_up, (fixture) => test_adapter_state (), tear_down));
    suite.add (new TestCase ("agent", set_up, (fixture) => test_agent (), tear_down));
    suite.add (new TestCase ("agent-loses-the-bus", () => {}, (fixture) => test_agent_loses_the_bus (), () => {}));
    TestSuite.get_root ().add_suite ((owned) suite);
    var status = Test.run ();
    application = null;
    /* The private bus goes away with the test: that must not end it first */
    app_bus.exit_on_close = false;
    bluez.exit_on_close = false;
    bus.stop ();
    return status;
}
