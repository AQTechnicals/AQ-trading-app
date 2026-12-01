import UIKit
import WebKit
import UserNotifications
import AudioToolbox

class MainViewController: UIViewController, WKNavigationDelegate, WKUIDelegate, WKScriptMessageHandler {

    private let keyServerUrl = "mta_server_url"
    private let keySyncConfig = "mta_sync_config"
    private let localAssetMarker = "LOCAL_STANDALONE"

    private var webView: WKWebView!
    private var alertPollerTimer: Timer?
    private var seenNativeAlerts = Set<String>()
    private var pendingPairKey: String?

    override var preferredStatusBarStyle: UIStatusBarStyle {
        return .lightContent
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = UIColor(red: 19/255.0, green: 23/255.0, blue: 34/255.0, alpha: 1.0)

        setupWebView()
        setupFloatingServerButton()
        loadInitialUrl()
        startBackgroundAlertPoller()
    }

    deinit {
        alertPollerTimer?.invalidate()
    }

    private func setupWebView() {
        let contentController = WKUserContentController()
        contentController.add(self, name: "iosBridge")

        let bridgeScript = """
        window.IOSBridge = {
            isNativeIOS: function() { return true; },
            showNotification: function(title, message, pairKey) {
                window.webkit.messageHandlers.iosBridge.postMessage({
                    action: 'showNotification',
                    title: String(title || 'AQ Trading Alert'),
                    message: String(message || ''),
                    pairKey: String(pairKey || '')
                });
            },
            vibrate: function(ms) {
                window.webkit.messageHandlers.iosBridge.postMessage({
                    action: 'vibrate',
                    ms: Number(ms || 250)
                });
            },
            saveSyncConfig: function(json) {
                window.webkit.messageHandlers.iosBridge.postMessage({
                    action: 'saveSyncConfig',
                    json: String(json || '')
                });
            },
            playAlertTone: function(tune) {
                window.webkit.messageHandlers.iosBridge.postMessage({
                    action: 'playAlertTone',
                    tune: String(tune || 'beep')
                });
            }
        };
        """
        let userScript = WKUserScript(source: bridgeScript, injectionTime: .atDocumentStart, forMainFrameOnly: false)
        contentController.addUserScript(userScript)

        let config = WKWebViewConfiguration()
        config.userContentController = contentController
        config.allowsInlineMediaPlayback = true
        config.mediaTypesRequiringUserActionForPlayback = []
        config.preferences.javaScriptEnabled = true
        config.preferences.setValue(true, forKey: "allowFileAccessFromFileURLs")
        config.setValue(true, forKey: "allowUniversalAccessFromFileURLs")

        webView = WKWebView(frame: .zero, configuration: config)
        webView.translatesAutoresizingMaskIntoConstraints = false
        webView.navigationDelegate = self
        webView.uiDelegate = self
        webView.isOpaque = false
        webView.backgroundColor = UIColor(red: 19/255.0, green: 23/255.0, blue: 34/255.0, alpha: 1.0)
        webView.scrollView.backgroundColor = UIColor(red: 19/255.0, green: 23/255.0, blue: 34/255.0, alpha: 1.0)
        webView.scrollView.bounces = false
        webView.allowsBackForwardNavigationGestures = true

        view.addSubview(webView)
        let guide = view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            webView.topAnchor.constraint(equalTo: guide.topAnchor),
            webView.bottomAnchor.constraint(equalTo: guide.bottomAnchor),
            webView.leadingAnchor.constraint(equalTo: guide.leadingAnchor),
            webView.trailingAnchor.constraint(equalTo: guide.trailingAnchor)
        ])
    }

    private func setupFloatingServerButton() {
        let btn = UIButton(type: .system)
        btn.translatesAutoresizingMaskIntoConstraints = false
        btn.setTitle("☁", for: .normal)
        btn.setTitleColor(UIColor(red: 154/255.0, green: 160/255.0, blue: 166/255.0, alpha: 1.0), for: .normal)
        btn.titleLabel?.font = UIFont.systemFont(ofSize: 13)
        btn.backgroundColor = UIColor(red: 30/255.0, green: 34/255.0, blue: 45/255.0, alpha: 0.45)
        btn.contentEdgeInsets = UIEdgeInsets(top: 5, left: 10, bottom: 5, right: 10)
        btn.layer.cornerRadius = 6
        btn.addTarget(self, action: #selector(onServerButtonTapped), for: .touchUpInside)

        view.addSubview(btn)
        let guide = view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            btn.leadingAnchor.constraint(equalTo: guide.leadingAnchor, constant: 8),
            btn.bottomAnchor.constraint(equalTo: guide.bottomAnchor, constant: -8)
        ])
    }

    @objc private func onServerButtonTapped() {
        showUrlSetupDialog(subtitle: "Choose Cloud/LAN Server URL or Standalone Mode:")
    }

    private func loadInitialUrl() {
        let saved = UserDefaults.standard.string(forKey: keyServerUrl) ?? ""
        if saved.isEmpty || saved == localAssetMarker {
            UserDefaults.standard.set(localAssetMarker, forKey: keyServerUrl)
            loadStandaloneAssets()
        } else if let url = URL(string: saved) {
            webView.load(URLRequest(url: url))
        } else {
            loadStandaloneAssets()
        }
    }

    private func loadStandaloneAssets() {
        if let indexUrl = Bundle.main.url(forResource: "index", withExtension: "html", subdirectory: "WebAssets") {
            let folderUrl = indexUrl.deletingLastPathComponent()
            webView.loadFileURL(indexUrl, allowingReadAccessTo: folderUrl)
        }
    }

    func onAppResume() {
        webView?.evaluateJavaScript("if(typeof pullCloudState==='function'){pullCloudState(false);}", completionHandler: nil)
    }

    func openPairFromNotification(_ pairKey: String) {
        pendingPairKey = pairKey
        evaluatePendingPair()
    }

    private func evaluatePendingPair() {
        guard let pairKey = pendingPairKey, !pairKey.isEmpty, webView != nil else { return }
        let safePair = pairKey.replacingOccurrences(of: "'", with: "\\'")
        let js = "if(typeof loadChartData==='function'&&typeof currentTf!=='undefined'){loadChartData('\(safePair)', currentTf);}"
        DispatchQueue.main.async {
            self.webView.evaluateJavaScript(js, completionHandler: nil)
        }
        pendingPairKey = nil
    }

    // MARK: - WKNavigationDelegate
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        evaluatePendingPair()
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        let current = UserDefaults.standard.string(forKey: keyServerUrl) ?? localAssetMarker
        if current != localAssetMarker {
            showUrlSetupDialog(subtitle: "Could not connect to server. Check the URL or switch to Standalone Mode:")
        }
    }

    // MARK: - WKUIDelegate (JS alert / confirm / prompt)
    func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping () -> Void) {
        let ac = UIAlertController(title: nil, message: message, preferredStyle: .alert)
        ac.addAction(UIAlertAction(title: "OK", style: .default) { _ in completionHandler() })
        present(ac, animated: true)
    }

    func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping (Bool) -> Void) {
        let ac = UIAlertController(title: nil, message: message, preferredStyle: .alert)
        ac.addAction(UIAlertAction(title: "OK", style: .default) { _ in completionHandler(true) })
        ac.addAction(UIAlertAction(title: "Cancel", style: .cancel) { _ in completionHandler(false) })
        present(ac, animated: true)
    }

    func webView(_ webView: WKWebView, runJavaScriptTextInputPanelWithPrompt prompt: String, defaultText: String?, initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping (String?) -> Void) {
        let ac = UIAlertController(title: nil, message: prompt, preferredStyle: .alert)
        ac.addTextField { tf in tf.text = defaultText }
        ac.addAction(UIAlertAction(title: "OK", style: .default) { _ in
            completionHandler(ac.textFields?.first?.text)
        })
        ac.addAction(UIAlertAction(title: "Cancel", style: .cancel) { _ in completionHandler(nil) })
        present(ac, animated: true)
    }

    // MARK: - WKScriptMessageHandler
    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.name == "iosBridge", let body = message.body as? [String: Any] else { return }
        let action = body["action"] as? String ?? ""

        switch action {
        case "showNotification":
            let title = body["title"] as? String ?? "AQ Trading Alert"
            let msg = body["message"] as? String ?? ""
            let pairKey = body["pairKey"] as? String ?? ""
            postAlertNotification(title: title, message: msg, pairKey: pairKey)
        case "vibrate":
            triggerVibration()
        case "saveSyncConfig":
            if let json = body["json"] as? String {
                UserDefaults.standard.set(json, forKey: keySyncConfig)
            }
        case "playAlertTone":
            let tune = body["tune"] as? String ?? "beep"
            playNativeTone(tune)
        default:
            break
        }
    }

    // MARK: - Native Notifications, Vibration, Sound
    private func postAlertNotification(title: String, message: String, pairKey: String) {
        let content = UNMutableNotificationContent()
        content.title = title.isEmpty ? "AQ Trading Alert" : title
        content.body = message
        content.sound = .default
        if !pairKey.isEmpty {
            content.userInfo = ["pairKey": pairKey]
        }
        let req = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(req, withCompletionHandler: nil)
    }

    private func triggerVibration() {
        let generator = UINotificationFeedbackGenerator()
        generator.notificationOccurred(.warning)
        AudioServicesPlaySystemSound(kSystemSoundID_Vibrate)
    }

    private func playNativeTone(_ tune: String) {
        if tune == "mute" { return }
        let soundID: SystemSoundID
        switch tune {
        case "double": soundID = 1007
        case "siren": soundID = 1005
        case "chime", "crystal": soundID = 1013
        case "radar": soundID = 1003
        default: soundID = 1007
        }
        AudioServicesPlaySystemSound(soundID)
    }

    // MARK: - Background Alert Poller
    private func resolveAlertBackendUrl() -> String {
        if let cfgJson = UserDefaults.standard.string(forKey: keySyncConfig),
           let data = cfgJson.data(using: .utf8),
           let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let syncUrl = (obj["syncUrl"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
           syncUrl.hasPrefix("http://") || syncUrl.hasPrefix("https://") {
            return syncUrl.hasSuffix("/") ? String(syncUrl.dropLast()) : syncUrl
        }
        if let serverUrl = UserDefaults.standard.string(forKey: keyServerUrl),
           serverUrl.hasPrefix("http://") || serverUrl.hasPrefix("https://") {
            return serverUrl.hasSuffix("/") ? String(serverUrl.dropLast()) : serverUrl
        }
        return ""
    }

    private func startBackgroundAlertPoller() {
        alertPollerTimer = Timer.scheduledTimer(withTimeInterval: 15.0, repeats: true) { [weak self] _ in
            self?.pollAlertsOnce()
        }
    }

    private func pollAlertsOnce() {
        let base = resolveAlertBackendUrl()
        guard !base.isEmpty, let url = URL(string: base + "/api/alerts/triggered") else { return }

        var req = URLRequest(url: url)
        req.timeoutInterval = 4.0

        URLSession.shared.dataTask(with: req) { [weak self] data, response, _ in
            guard let self = self,
                  let http = response as? HTTPURLResponse, http.statusCode == 200,
                  let data = data,
                  let arr = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { return }

            let firstSync = self.seenNativeAlerts.isEmpty
            for item in arr {
                let id = item["id"] as? String ?? ""
                let time = (item["time"] as? NSNumber)?.int64Value ?? 0
                let key = "\(id)_\(time)"
                if key == "_0" || self.seenNativeAlerts.contains(key) { continue }
                self.seenNativeAlerts.insert(key)
                if firstSync { continue }

                let title = item["title"] as? String ?? "AQ Trading Alert"
                let msg = item["msg"] as? String ?? "Price alert triggered!"
                let pairKey = item["pairKey"] as? String ?? ""
                let sound = item["sound"] as? String ?? "beep"

                DispatchQueue.main.async {
                    self.postAlertNotification(title: title, message: msg, pairKey: pairKey)
                    self.triggerVibration()
                    self.playNativeTone(sound)
                }
            }
        }.resume()
    }

    // MARK: - Server Mode Dialog
    private func showUrlSetupDialog(subtitle: String) {
        let ac = UIAlertController(title: "AQ Trading App - Mode", message: subtitle, preferredStyle: .alert)
        ac.addTextField { tf in
            tf.placeholder = "http://192.168.1.x:8000 or https://your-app.onrender.com"
            let current = UserDefaults.standard.string(forKey: self.keyServerUrl) ?? ""
            if current != self.localAssetMarker {
                tf.text = current
            }
            tf.autocapitalizationType = .none
            tf.keyboardType = .URL
        }

        ac.addAction(UIAlertAction(title: "Connect URL", style: .default) { _ in
            var u = (ac.textFields?.first?.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if !u.isEmpty {
                if !u.hasPrefix("http://") && !u.hasPrefix("https://") {
                    u = "http://" + u
                }
                UserDefaults.standard.set(u, forKey: self.keyServerUrl)
                if let url = URL(string: u) {
                    self.webView.load(URLRequest(url: url))
                }
            } else {
                UserDefaults.standard.set(self.localAssetMarker, forKey: self.keyServerUrl)
                self.loadStandaloneAssets()
            }
        })

        ac.addAction(UIAlertAction(title: "Standalone Mode", style: .default) { _ in
            UserDefaults.standard.set(self.localAssetMarker, forKey: self.keyServerUrl)
            self.loadStandaloneAssets()
        })

        ac.addAction(UIAlertAction(title: "Sync Settings", style: .default) { _ in
            self.webView?.evaluateJavaScript("var b=document.getElementById('btn-sync');if(b)b.click();", completionHandler: nil)
        })

        ac.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        present(ac, animated: true)
    }
}
