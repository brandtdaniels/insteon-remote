# Tether test: reach the Mac mini through iroh from a phone hotspot

Goal: show the iroh route works from a different network (cellular), and measure it.
Nothing here touches your Hub, the real insteon-server, or any device. The Mac mini serves a
stand-in web page, and iroh carries requests to it. About 10 minutes.

You need: the Mac mini, a laptop (Apple silicon Mac), and your phone's Personal Hotspot.

## 0. Before leaving the home network (laptop and Mac mini on the same Wi-Fi)

On the Mac mini, copy the program somewhere the laptop can get it (AirDrop works):

    cp ~/Developer/spikes/insteon-transport-iroh-mac/target/release/insteon-transport-iroh ~/Desktop/

On the laptop, after receiving it:

    chmod +x ~/Desktop/insteon-transport-iroh
    xattr -d com.apple.quarantine ~/Desktop/insteon-transport-iroh 2>/dev/null; true

## 1. On the Mac mini (stays on home Wi-Fi), two Terminal windows

Window 1, the stand-in service:

    mkdir -p /tmp/tether && echo '{"status":"ok"}' > /tmp/tether/health
    cd /tmp/tether && python3 -m http.server 8080 --bind 127.0.0.1

Window 2, the iroh side (no --relay, so it uses n0's public relays):

    ~/Desktop/insteon-transport-iroh serve --key /tmp/tether-key --service 127.0.0.1:8080

It prints a line starting `iroh1:`. That is the ticket. Copy it (it is safe to share with
yourself; anyone holding it can reach the stand-in page only while this runs).

## 2. On the laptop: join the phone hotspot, then

    ~/Desktop/insteon-transport-iroh dial --ticket 'PASTE_TICKET_HERE' --listen 127.0.0.1:8181

In a second laptop Terminal window:

    # first request: includes connection setup
    curl -s -o /dev/null -w 'first: %{http_code} %{time_total}s\n' http://127.0.0.1:8181/health
    # next 20 requests
    for i in $(seq 20); do curl -s -o /dev/null -w '%{time_total}\n' http://127.0.0.1:8181/health; done | sort -n | sed -n '10,11p'

Write down: first time, and the middle two of the 20 (the median).
A first time near 300 to 1000 ms with later requests under 100 ms means: relay first, then a
direct path. Later requests staying above 100 ms means it stayed on the relay.

## 3. Optional: a network change

With the dial window still running, turn the laptop Wi-Fi off and on (or move it from the hotspot
to another Wi-Fi), wait 10 seconds, and run the single curl again. Note whether it answers and how long.

## 4. Clean up

Ctrl-C both Mac mini windows and the laptop dial window. Then on the Mac mini:

    rm -rf /tmp/tether /tmp/tether-key ~/Desktop/insteon-transport-iroh

Tell me the three numbers (first, median, after a network change) and whether anything failed.
