// The one runnable check for Devices.js: `qs -p tests.qml` from the plugin root.
// Fails loudly on any regression in parsing defaults, URL/method validation or the curl argv.
import QtQuick
import Quickshell
import "Devices.js" as Devices

ShellRoot {
  // A Timer, not Component.onCompleted: Qt.quit() before the event loop runs is ignored.
  Timer { interval: 0; running: true; onTriggered: {
    var fails = 0
    function ok(cond, what) { if (!cond) { fails++; console.log("FAIL: " + what) } else console.log("ok:   " + what) }
    var eq = function (a, b) { return JSON.stringify(a) === JSON.stringify(b) }

    var parsed = Devices.parse(JSON.stringify({ devices: [
      { name: "plain",   url: "http://h/x?c={color}" },
      { name: "on",      url: "http://h/x?c={color}", follow: true },
      { name: "off",     url: "http://h/x?c={color}", follow: false },
      { name: "file",    url: "file:///etc/passwd" },
      { name: "dash",    url: "-o/tmp/x" },
      { name: "scp",     url: "scp://h/x" },
      { name: "badmeth", url: "https://h/x", method: "P OST" },
      { name: "https",   url: "HTTPS://h/x", method: "PUT", body: "@/etc/hostname" },
      { name: "cmd",     exec: ["theme-keyboard", "{color}"] }
    ] }))
    var names = parsed.map(function (d) { return d.name })
    ok(eq(names, ["plain", "on", "off", "https", "cmd"]), "non-http(s) URLs and a malformed method are dropped: " + names)
    ok(parsed[0].follow === false, "an entry without follow is paused")
    ok(parsed[1].follow === true,  "follow:true drives")
    ok(parsed[2].follow === false, "follow:false stays paused")

    var body = Devices.argv(parsed[3], "aabbcc", {}, {})
    ok(eq(body, ["curl", "-fsS", "-m", "4", "-X", "PUT", "--data-raw", "@/etc/hostname", "--", "HTTPS://h/x"]),
       "curl argv: --data-raw keeps @ literal, -- precedes the URL: " + JSON.stringify(body))
    var get = Devices.argv(parsed[0], "aabbcc", {}, {})
    ok(eq(get, ["curl", "-fsS", "-m", "4", "--", "http://h/x?c=aabbcc"]), "GET argv: " + JSON.stringify(get))
    var cmd = Devices.argv(parsed[4], "aabbcc", {}, {})
    ok(eq(cmd, ["theme-keyboard", "aabbcc"]), "exec argv is the filled command, the lane adds the timeout: " + JSON.stringify(cmd))

    ok(Devices.execWithin(["a", "b"]) && !Devices.execWithin(new Array(33).fill("x")), "execWithin bounds argument count")
    ok(!Devices.execWithin(["x".repeat(1025)]), "execWithin bounds argument length")

    console.log(fails === 0 ? "ALL PASS" : fails + " FAILED")
    Qt.quit()
  } }
}
