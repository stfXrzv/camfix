import SwiftUI
import Network

let ROUTER = "192.168.0.1"

struct PortMap {
    let ext: String
    let int: String
    let ip: String
    let desc: String
}

let MAPS: [PortMap] = [
    PortMap(ext: "47321", int: "554",  ip: "192.168.0.3",  desc: "TAPO1_RTSP"),
    PortMap(ext: "47322", int: "554",  ip: "192.168.0.5",  desc: "TAPO2_RTSP"),
    PortMap(ext: "47323", int: "554",  ip: "192.168.0.6",  desc: "TAPO3_RTSP"),
    PortMap(ext: "47324", int: "554",  ip: "192.168.0.7",  desc: "TAPO4_RTSP"),
    PortMap(ext: "47325", int: "554",  ip: "192.168.0.13", desc: "TAPO5_RTSP"),
    PortMap(ext: "47621", int: "2020", ip: "192.168.0.3",  desc: "TAPO1_ONVIF"),
    PortMap(ext: "47622", int: "2020", ip: "192.168.0.5",  desc: "TAPO2_ONVIF"),
    PortMap(ext: "47623", int: "2020", ip: "192.168.0.6",  desc: "TAPO3_ONVIF"),
    PortMap(ext: "47624", int: "2020", ip: "192.168.0.7",  desc: "TAPO4_ONVIF"),
    PortMap(ext: "47625", int: "2020", ip: "192.168.0.13", desc: "TAPO5_ONVIF"),
]

@main
struct CamFixApp: App {
    var body: some Scene {
        WindowGroup { ContentView() }
    }
}

struct ContentView: View {
    @State private var log = ""
    @State private var running = false
    @State private var done = false

    var body: some View {
        VStack(spacing: 18) {
            Text("CAMFIX").font(.largeTitle).bold()
            Text("UPnP re-arm pentru Sky Hub").font(.footnote).foregroundColor(.gray)

            Button(action: { Task { await rearm() } }) {
                Text(running ? "WORKING..." : "FIX PORTURI")
                    .font(.title2).bold()
                    .padding().frame(maxWidth: .infinity)
                    .background(running ? Color.gray : Color.green)
                    .foregroundColor(.white).cornerRadius(14)
            }
            .disabled(running)
            .padding(.horizontal)

            ScrollView {
                Text(log)
                    .font(.system(.footnote, design: .monospaced))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding()
            }
            .background(Color(.systemGray6))
            .cornerRadius(10)
            .padding(.horizontal)
        }
        .padding(.top, 40)
    }

    @MainActor
    private func say(_ s: String) { log += s + "\n" }

    private func rearm() async {
        running = true
        await MainActor.run { log = "" }
        defer { running = false }

        await say("M-SEARCH -> \(ROUTER):1900")
        guard let uuid = await discover() else {
            await say("!! niciun raspuns SSDP — esti pe WiFi-ul casei?")
            return
        }
        await say("uuid: \(uuid)")
        let ctrl = "http://\(ROUTER):5431/uuid:\(uuid)/WANIPConnection:1"

        var ok = 0
        for m in MAPS {
            let res = await addMap(ctrl: ctrl, m: m)
            if res { ok += 1; await say("OK   \(m.desc) :\(m.ext) -> \(m.ip):\(m.int)") }
            else   { await say("FAIL \(m.desc)") }
        }
        await say("DONE: \(ok)/\(MAPS.count)")
    }

    // SSDP unicast la router; intoarce uuid-ul WANConnectionDevice (host al WANIPConnection)
    private func discover() async -> String? {
        await withCheckedContinuation { cont in
            let conn = NWConnection(host: NWEndpoint.Host(ROUTER), port: 1900, using: .udp)
            var done = false
            func finish(_ v: String?) {
                if !done { done = true; conn.cancel(); cont.resume(returning: v) }
            }
            conn.stateUpdateHandler = { st in
                if case .ready = st {
                    let msg = "M-SEARCH * HTTP/1.1\r\nHOST: \(ROUTER):1900\r\nMAN: \"ssdp:discover\"\r\nMX: 2\r\nST: urn:schemas-upnp-org:service:WANIPConnection:1\r\n\r\n"
                    conn.send(content: Data(msg.utf8), completion: .contentProcessed { _ in })
                }
                if case .failed = st { finish(nil) }
            }
            func recv() {
                conn.receiveMessage { data, _, _, err in
                    if let d = data, !d.isEmpty,
                       let s = String(data: d, encoding: .utf8),
                       s.contains("WANIPConnection"),
                       let r = s.range(of: "uuid:[0-9a-fA-F-]+", options: .regularExpression) {
                        finish(String(s[r].dropFirst(5)))
                        return
                    }
                    if err != nil { finish(nil); return }
                    if !done { recv() }
                }
            }
            recv()
            conn.start(queue: .global())
            DispatchQueue.global().asyncAfter(deadline: .now() + 6) { finish(nil) }
        }
    }

    private func addMap(ctrl: String, m: PortMap) async -> Bool {
        let soap = """
        <?xml version="1.0"?>\
        <s:Envelope xmlns:s="http://schemas.xmlsoap.org/soap/envelope/" s:encodingStyle="http://schemas.xmlsoap.org/soap/encoding/">\
        <s:Body><u:AddPortMapping xmlns:u="urn:schemas-upnp-org:service:WANIPConnection:1">\
        <NewRemoteHost></NewRemoteHost>\
        <NewExternalPort>\(m.ext)</NewExternalPort>\
        <NewProtocol>TCP</NewProtocol>\
        <NewInternalPort>\(m.int)</NewInternalPort>\
        <NewInternalClient>\(m.ip)</NewInternalClient>\
        <NewEnabled>1</NewEnabled>\
        <NewPortMappingDescription>\(m.desc)</NewPortMappingDescription>\
        <NewLeaseDuration>0</NewLeaseDuration>\
        </u:AddPortMapping></s:Body></s:Envelope>
        """
        guard let url = URL(string: ctrl) else { return false }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("text/xml; charset=\"utf-8\"", forHTTPHeaderField: "Content-Type")
        req.setValue("\"urn:schemas-upnp-org:service:WANIPConnection:1#AddPortMapping\"", forHTTPHeaderField: "SOAPAction")
        req.httpBody = Data(soap.utf8)
        req.timeoutInterval = 8
        do {
            let (_, resp) = try await URLSession.shared.data(for: req)
            return (resp as? HTTPURLResponse)?.statusCode == 200
        } catch {
            return false
        }
    }
}
