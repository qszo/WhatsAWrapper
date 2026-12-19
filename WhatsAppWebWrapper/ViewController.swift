import UIKit
import WebKit
import AVFoundation
import Photos

/// Main view controller that hosts WhatsApp Web inside a WKWebView configured
/// for desktop-mode WebRTC calling on iPhone (including iOS 14.5.1 / iPhone XS).
final class ViewController: UIViewController {

    // MARK: - Constants

    private enum Constants {
        static let whatsappURL = URL(string: "https://web.whatsapp.com")!
        /// Modern macOS Safari desktop UA (matches the requested spoofing profile).
        static let safariDesktopUserAgent =
            "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) " +
            "AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.2 Safari/605.1.15"
        /// Chrome-on-macOS desktop UA fallback (sometimes passes WA Web checks differently).
        static let chromeDesktopUserAgent =
            "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) " +
            "AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36"
        static let userAgentDefaultsKey = "WhatsAppWrapper.UserAgentMode"
        static let processPool = WKProcessPool()
    }

    private enum UserAgentMode: String {
        case safari
        case chrome

        var title: String {
            switch self {
            case .safari: return "Safari macOS (Default)"
            case .chrome: return "Chrome macOS"
            }
        }

        var userAgent: String {
            switch self {
            case .safari: return Constants.safariDesktopUserAgent
            case .chrome: return Constants.chromeDesktopUserAgent
            }
        }
    }

    // MARK: - Properties

    private var webView: WKWebView!
    private var progressView: UIProgressView!
    private var reloadButton: UIButton!
    private var estimatedProgressObserver: NSKeyValueObservation?
    private var titleObserver: NSKeyValueObservation?

    // MARK: - Lifecycle

    override var preferredStatusBarStyle: UIStatusBarStyle {
        if #available(iOS 13.0, *) { return .lightContent } else { return .lightContent }
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = UIColor(red: 0.07, green: 0.10, blue: 0.11, alpha: 1.0) // WhatsApp dark-ish backdrop
        configureWebView()
        configureUI()
        requestMediaPermissionsIfNeeded()
        loadWhatsApp()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        // Keep webview filling the safe area.
        webView.frame = view.bounds
        layoutProgressView()
    }

    // MARK: - Setup

    private func currentUserAgentMode() -> UserAgentMode {
        let raw = UserDefaults.standard.string(forKey: Constants.userAgentDefaultsKey)
        return UserAgentMode(rawValue: raw ?? "") ?? .safari
    }

    private func applyUserAgentMode(_ mode: UserAgentMode, reload: Bool) {
        UserDefaults.standard.set(mode.rawValue, forKey: Constants.userAgentDefaultsKey)
        webView.customUserAgent = mode.userAgent
        if reload {
            loadWhatsApp()
        }
    }

    private func configureWebView() {
        let config = WKWebViewConfiguration()
        config.processPool = Constants.processPool

        // Persist cookies, IndexedDB, LocalStorage across launches.
        config.websiteDataStore = WKWebsiteDataStore.default()

        // Media/WebRTC configuration.
        config.allowsInlineMediaPlayback = true
        config.allowsAirPlayForMediaPlayback = true
        if #available(iOS 10.0, *) {
            config.mediaTypesRequiringUserActionForPlayback = []
        }
        if #available(iOS 13.0, *) {
            // Allows getUserMedia in WKWebView without extra gestures where supported.
            config.defaultWebpagePreferences.preferredContentMode = .desktop
        }

        let preferences = WKPreferences()
        preferences.javaScriptCanOpenWindowsAutomatically = true
        config.preferences = preferences

        let pagePreferences = WKWebpagePreferences()
        pagePreferences.allowsContentJavaScript = true
        if #available(iOS 13.0, *) {
            pagePreferences.preferredContentMode = .desktop
        }
        config.defaultWebpagePreferences = pagePreferences

        // User scripts: polyfills at document start, mobile adaptation at document end.
        let controller = WKUserContentController()
        controller.addUserScript(Self.makePolyfillUserScript())
        controller.addUserScript(Self.makeViewportUserScript())
        controller.addUserScript(Self.makeMobileAdaptationUserScript())
        controller.add(self, name: "iosBridge")
        config.userContentController = controller

        let webView = WKWebView(frame: .zero, configuration: config)
        webView.customUserAgent = currentUserAgentMode().userAgent
        webView.navigationDelegate = self
        webView.uiDelegate = self
        webView.allowsBackForwardNavigationGestures = true
        webView.isOpaque = false
        webView.backgroundColor = .black
        webView.scrollView.backgroundColor = .black
        webView.scrollView.bounces = true
        webView.scrollView.contentInsetAdjustmentBehavior = .never

        // No iOS 15+ inspection APIs used; keep deployment target strict iOS 14.0.
        self.webView = webView
        view.addSubview(webView)
    }

    private func configureUI() {
        let progress = UIProgressView(progressViewStyle: .bar)
        progress.progressTintColor = UIColor(red: 0.15, green: 0.68, blue: 0.38, alpha: 1.0) // WhatsApp green
        progress.trackTintColor = .clear
        progress.alpha = 0
        view.addSubview(progress)
        self.progressView = progress

        // Small recovery button (useful if WA Web gets stuck on an error page).
        let button = UIButton(type: .system)
        button.setTitle("Reload", for: .normal)
        button.titleLabel?.font = UIFont.systemFont(ofSize: 13, weight: .semibold)
        button.setTitleColor(.white, for: .normal)
        button.backgroundColor = UIColor(white: 0.1, alpha: 0.55)
        button.layer.cornerRadius = 14
        button.contentEdgeInsets = UIEdgeInsets(top: 6, left: 10, bottom: 6, right: 10)
        button.addTarget(self, action: #selector(reloadTapped), for: .touchUpInside)
        button.addGestureRecognizer(UILongPressGestureRecognizer(target: self, action: #selector(reloadLongPressed(_:))))
        view.addSubview(button)
        self.reloadButton = button

        layoutProgressView()

        estimatedProgressObserver = webView.observe(\.estimatedProgress, options: [.new]) { [weak self] webView, _ in
            self?.updateProgress(Float(webView.estimatedProgress))
        }

        // Pull-to-refresh.
        let refreshControl = UIRefreshControl()
        refreshControl.tintColor = .white
        refreshControl.addTarget(self, action: #selector(handleRefresh(_:)), for: .valueChanged)
        webView.scrollView.refreshControl = refreshControl
    }

    private func layoutProgressView() {
        let top = view.safeAreaInsets.top
        progressView.frame = CGRect(x: 0, y: top, width: view.bounds.width, height: 2)
        view.bringSubviewToFront(progressView)

        if let reloadButton = reloadButton {
            let size = CGSize(width: 72, height: 28)
            let x = view.bounds.width - size.width - 10 - view.safeAreaInsets.right
            let y = top + 6
            reloadButton.frame = CGRect(origin: CGPoint(x: x, y: y), size: size)
            view.bringSubviewToFront(reloadButton)
        }
    }

    private func updateProgress(_ value: Float) {
        progressView.alpha = 1
        progressView.setProgress(value, animated: true)
        if value >= 1.0 {
            UIView.animate(withDuration: 0.25, delay: 0.2, options: .curveEaseOut, animations: {
                self.progressView.alpha = 0
            }, completion: { _ in
                self.progressView.setProgress(0, animated: false)
            })
        }
    }

    // MARK: - Loading

    private func loadWhatsApp() {
        var request = URLRequest(url: Constants.whatsappURL)
        request.cachePolicy = .useProtocolCachePolicy
        request.timeoutInterval = 60
        webView.load(request)
    }

    @objc private func handleRefresh(_ sender: UIRefreshControl) {
        webView.reload()
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
            sender.endRefreshing()
        }
    }

    @objc private func reloadTapped() {
        if webView.url != nil {
            webView.reload()
        } else {
            loadWhatsApp()
        }
    }

    @objc private func reloadLongPressed(_ gesture: UILongPressGestureRecognizer) {
        guard gesture.state == .began else { return }
        let current = currentUserAgentMode()
        let alert = UIAlertController(
            title: "WhatsApp Web Options",
            message: "If WhatsApp shows an error page, try clearing site data or switching the desktop user-agent.\n\nCurrent UA: \(current.title)",
            preferredStyle: .actionSheet
        )
        alert.addAction(UIAlertAction(title: "Reload Page", style: .default, handler: { [weak self] _ in
            self?.webView.reload()
        }))
        alert.addAction(UIAlertAction(title: "Reload Home (web.whatsapp.com)", style: .default, handler: { [weak self] _ in
            self?.loadWhatsApp()
        }))

        let safariTitle = current == .safari ? "✓ Use Safari macOS UA" : "Use Safari macOS UA"
        alert.addAction(UIAlertAction(title: safariTitle, style: .default, handler: { [weak self] _ in
            self?.applyUserAgentMode(.safari, reload: true)
        }))

        let chromeTitle = current == .chrome ? "✓ Use Chrome macOS UA" : "Use Chrome macOS UA"
        alert.addAction(UIAlertAction(title: chromeTitle, style: .default, handler: { [weak self] _ in
            self?.applyUserAgentMode(.chrome, reload: true)
        }))

        alert.addAction(UIAlertAction(title: "Clear Site Data & Reload", style: .destructive, handler: { [weak self] _ in
            self?.clearWebsiteDataAndReload()
        }))
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))

        if let pop = alert.popoverPresentationController {
            pop.sourceView = reloadButton
            pop.sourceRect = reloadButton.bounds
        }
        present(alert, animated: true)
    }

    private func clearWebsiteDataAndReload() {
        let types = WKWebsiteDataStore.allWebsiteDataTypes()
        let store = webView.configuration.websiteDataStore
        store.fetchDataRecords(ofTypes: types) { [weak self] records in
            let waRecords = records.filter { record in
                let name = record.displayName.lowercased()
                return name.contains("whatsapp") || name.contains("whatsapp.net")
            }
            let toRemove = waRecords.isEmpty ? records : waRecords
            store.removeData(ofTypes: types, for: toRemove) {
                DispatchQueue.main.async {
                    self?.loadWhatsApp()
                }
            }
        }
    }

    // MARK: - Permissions

    /// Proactively request camera/mic/photo permissions so WebRTC calls work smoothly.
    private func requestMediaPermissionsIfNeeded() {
        AVCaptureDevice.requestAccess(for: .video) { granted in
            print("[WhatsAppWrapper] Camera permission granted: \(granted)")
        }
        AVCaptureDevice.requestAccess(for: .audio) { granted in
            print("[WhatsAppWrapper] Microphone permission granted: \(granted)")
        }
        if #available(iOS 14, *) {
            PHPhotoLibrary.requestAuthorization(for: .readWrite) { status in
                print("[WhatsAppWrapper] Photo library auth: \(status.rawValue)")
            }
        } else {
            PHPhotoLibrary.requestAuthorization { status in
                print("[WhatsAppWrapper] Photo library auth: \(status.rawValue)")
            }
        }
    }

    // MARK: - User Scripts

    /// Polyfill shim for missing Web APIs on iOS 14.5.1 WebKit.
    private static func makePolyfillUserScript() -> WKUserScript {
        let js = """
        (function() {
            'use strict';
            if (window.__waPolyfillsApplied) return;
            window.__waPolyfillsApplied = true;

            // Desktop-compatibility hints (helps WhatsApp Web feature detection on mobile WebKit).
            try {
                var nav = window.navigator;
                var ua = (nav && nav.userAgent) || '';
                var isChromeUA = ua.indexOf('Chrome/') !== -1;
                var isSafariUA = !isChromeUA && ua.indexOf('Safari/') !== -1;
                if (nav) {
                    if (navigator.platform !== 'MacIntel') {
                        try { Object.defineProperty(navigator, 'platform', { get: function() { return 'MacIntel'; }, configurable: true }); } catch (e) {}
                    }
                    // Keep touch capability intact (iPhone has touch). Some WA checks use this,
                    // but forcing 0 can break touch interactions; leave native value.

                    if (isChromeUA) {
                        try { Object.defineProperty(navigator, 'vendor', { get: function() { return 'Google Inc.'; }, configurable: true }); } catch (e) {}
                        if (!window.chrome) { window.chrome = { runtime: {} }; }
                        if (!navigator.userAgentData) {
                            try {
                                Object.defineProperty(navigator, 'userAgentData', {
                                    get: function() {
                                        return {
                                            brands: [
                                                { brand: 'Chromium', version: '131' },
                                                { brand: 'Google Chrome', version: '131' },
                                                { brand: 'Not_A Brand', version: '24' }
                                            ],
                                            mobile: false,
                                            platform: 'macOS',
                                            getHighEntropyValues: function() {
                                                return Promise.resolve({
                                                    platform: 'macOS',
                                                    platformVersion: '14.0.0',
                                                    architecture: 'x86',
                                                    model: '',
                                                    uaFullVersion: '131.0.0.0',
                                                    fullVersionList: [
                                                        { brand: 'Chromium', version: '131.0.0.0' },
                                                        { brand: 'Google Chrome', version: '131.0.0.0' },
                                                        { brand: 'Not_A Brand', version: '24.0.0.0' }
                                                    ]
                                                });
                                            }
                                        };
                                    },
                                    configurable: true
                                });
                            } catch (e) {}
                        }
                    } else if (isSafariUA) {
                        try { Object.defineProperty(navigator, 'vendor', { get: function() { return 'Apple Computer, Inc.'; }, configurable: true }); } catch (e) {}
                    }
                }
            } catch (e) { /* no-op */ }

            // Array.prototype.at
            if (!Array.prototype.at) {
                Object.defineProperty(Array.prototype, 'at', {
                    value: function(n) {
                        n = Math.trunc(n) || 0;
                        if (n < 0) n += this.length;
                        if (n < 0 || n >= this.length) return undefined;
                        return this[n];
                    },
                    writable: true, enumerable: false, configurable: true
                });
            }
            // String.prototype.at
            if (!String.prototype.at) {
                Object.defineProperty(String.prototype, 'at', {
                    value: function(n) {
                        n = Math.trunc(n) || 0;
                        if (n < 0) n += this.length;
                        if (n < 0 || n >= this.length) return undefined;
                        return this[n];
                    },
                    writable: true, enumerable: false, configurable: true
                });
            }
            // TypedArray.prototype.at
            (function() {
                var types = [Int8Array, Uint8Array, Uint8ClampedArray, Int16Array, Uint16Array,
                             Int32Array, Uint32Array, Float32Array, Float64Array];
                if (typeof BigInt64Array !== 'undefined') types.push(BigInt64Array);
                if (typeof BigUint64Array !== 'undefined') types.push(BigUint64Array);
                types.forEach(function(T) {
                    if (T && T.prototype && !T.prototype.at) {
                        Object.defineProperty(T.prototype, 'at', {
                            value: function(n) {
                                n = Math.trunc(n) || 0;
                                if (n < 0) n += this.length;
                                if (n < 0 || n >= this.length) return undefined;
                                return this[n];
                            },
                            writable: true, enumerable: false, configurable: true
                        });
                    }
                });
            })();

            // Object.hasOwn
            if (!Object.hasOwn) {
                Object.defineProperty(Object, 'hasOwn', {
                    value: function(obj, prop) {
                        return Object.prototype.hasOwnProperty.call(obj, prop);
                    },
                    writable: true, enumerable: false, configurable: true
                });
            }

            // structuredClone (basic polyfill sufficient for common WA usage)
            if (typeof globalThis.structuredClone !== 'function') {
                globalThis.structuredClone = function(value) {
                    if (value === undefined) return undefined;
                    // Prefer native deep clone via MessageChannel when available for complex types.
                    // Fallback to JSON for plain data.
                    try {
                        return JSON.parse(JSON.stringify(value));
                    } catch (e) {
                        // Last resort: shallow-ish manual clone for simple objects/arrays.
                        if (Array.isArray(value)) return value.map(function(v) { return globalThis.structuredClone(v); });
                        if (value && typeof value === 'object') {
                            var out = {};
                            Object.keys(value).forEach(function(k) { out[k] = globalThis.structuredClone(value[k]); });
                            return out;
                        }
                        return value;
                    }
                };
            }

            // Promise.any / AggregateError (basic)
            if (typeof AggregateError === 'undefined') {
                function AggregateError(errors, message) {
                    var err = Error(message || 'All promises were rejected');
                    err.name = 'AggregateError';
                    err.errors = errors || [];
                    return err;
                }
                globalThis.AggregateError = AggregateError;
            }
            if (!Promise.any) {
                Promise.any = function(promises) {
                    return new Promise(function(resolve, reject) {
                        var list = Array.from(promises);
                        if (list.length === 0) {
                            reject(new AggregateError([], 'All promises were rejected'));
                            return;
                        }
                        var rejectionCount = 0;
                        var errors = new Array(list.length);
                        list.forEach(function(p, i) {
                            Promise.resolve(p).then(resolve, function(err) {
                                errors[i] = err;
                                rejectionCount++;
                                if (rejectionCount === list.length) {
                                    reject(new AggregateError(errors, 'All promises were rejected'));
                                }
                            });
                        });
                    });
                };
            }

            // Promise.allSettled (should exist in iOS 14 but guard anyway)
            if (!Promise.allSettled) {
                Promise.allSettled = function(promises) {
                    return Promise.all(Array.from(promises).map(function(p) {
                        return Promise.resolve(p).then(
                            function(value) { return { status: 'fulfilled', value: value }; },
                            function(reason) { return { status: 'rejected', reason: reason }; }
                        );
                    }));
                };
            }

            // Promise.withResolvers
            if (!Promise.withResolvers) {
                Promise.withResolvers = function() {
                    var resolve, reject;
                    var promise = new Promise(function(res, rej) { resolve = res; reject = rej; });
                    return { promise: promise, resolve: resolve, reject: reject };
                };
            }

            // Object.groupBy / Map.groupBy
            if (!Object.groupBy) {
                Object.groupBy = function(items, callbackfn) {
                    var obj = Object.create(null);
                    var i = 0;
                    for (var item of items) {
                        var key = callbackfn(item, i++);
                        var k = (typeof key === 'object' && key !== null) ? key : String(key);
                        if (!Object.prototype.hasOwnProperty.call(obj, k)) obj[k] = [];
                        obj[k].push(item);
                    }
                    return obj;
                };
            }
            if (typeof Map !== 'undefined' && !Map.groupBy) {
                Map.groupBy = function(items, callbackfn) {
                    var map = new Map();
                    var i = 0;
                    for (var item of items) {
                        var key = callbackfn(item, i++);
                        if (!map.has(key)) map.set(key, []);
                        map.get(key).push(item);
                    }
                    return map;
                };
            }

            // Array newer methods used by modern bundles
            if (!Array.prototype.findLast) {
                Object.defineProperty(Array.prototype, 'findLast', {
                    value: function(predicate, thisArg) {
                        for (var i = this.length - 1; i >= 0; i--) {
                            if (predicate.call(thisArg, this[i], i, this)) return this[i];
                        }
                        return undefined;
                    }, writable: true, enumerable: false, configurable: true
                });
            }
            if (!Array.prototype.findLastIndex) {
                Object.defineProperty(Array.prototype, 'findLastIndex', {
                    value: function(predicate, thisArg) {
                        for (var i = this.length - 1; i >= 0; i--) {
                            if (predicate.call(thisArg, this[i], i, this)) return i;
                        }
                        return -1;
                    }, writable: true, enumerable: false, configurable: true
                });
            }
            if (!Array.prototype.toSorted) {
                Object.defineProperty(Array.prototype, 'toSorted', {
                    value: function(compareFn) { return Array.prototype.slice.call(this).sort(compareFn); },
                    writable: true, enumerable: false, configurable: true
                });
            }
            if (!Array.prototype.toReversed) {
                Object.defineProperty(Array.prototype, 'toReversed', {
                    value: function() { return Array.prototype.slice.call(this).reverse(); },
                    writable: true, enumerable: false, configurable: true
                });
            }
            if (!Array.prototype.toSpliced) {
                Object.defineProperty(Array.prototype, 'toSpliced', {
                    value: function(start, deleteCount) {
                        var arr = Array.prototype.slice.call(this);
                        var args = Array.prototype.slice.call(arguments);
                        Array.prototype.splice.apply(arr, args);
                        return arr;
                    }, writable: true, enumerable: false, configurable: true
                });
            }
            if (!Array.prototype.with) {
                Object.defineProperty(Array.prototype, 'with', {
                    value: function(index, value) {
                        var len = this.length;
                        var i = Number(index);
                        if (i < 0) i = len + i;
                        if (i < 0 || i >= len) throw new RangeError('Invalid index');
                        var copy = Array.prototype.slice.call(this);
                        copy[i] = value;
                        return copy;
                    }, writable: true, enumerable: false, configurable: true
                });
            }

            // URL.canParse
            if (typeof URL !== 'undefined' && !URL.canParse) {
                URL.canParse = function(url, base) {
                    try { new URL(url, base); return true; } catch (e) { return false; }
                };
            }

            // crypto.randomUUID
            try {
                if (window.crypto && !window.crypto.randomUUID) {
                    window.crypto.randomUUID = function() {
                        var bytes = new Uint8Array(16);
                        (window.crypto.getRandomValues || function(b){ for (var i=0;i<b.length;i++) b[i]=Math.floor(Math.random()*256); })(bytes);
                        bytes[6] = (bytes[6] & 0x0f) | 0x40;
                        bytes[8] = (bytes[8] & 0x3f) | 0x80;
                        var hex = Array.from(bytes).map(function(b){ return b.toString(16).padStart(2,'0'); }).join('');
                        return hex.slice(0,8)+'-'+hex.slice(8,12)+'-'+hex.slice(12,16)+'-'+hex.slice(16,20)+'-'+hex.slice(20);
                    };
                }
            } catch (e) {}

            // String.prototype.replaceAll
            if (!String.prototype.replaceAll) {
                Object.defineProperty(String.prototype, 'replaceAll', {
                    value: function(search, replacement) {
                        if (Object.prototype.toString.call(search) === '[object RegExp]') {
                            if (!search.global) throw new TypeError('replaceAll must be called with a global RegExp');
                            return this.replace(search, replacement);
                        }
                        return this.split(String(search)).join(String(replacement));
                    },
                    writable: true, enumerable: false, configurable: true
                });
            }

            // globalThis
            if (typeof globalThis === 'undefined') {
                Object.defineProperty(window, 'globalThis', { value: window, configurable: true, enumerable: false, writable: true });
            }

            // queueMicrotask
            if (typeof globalThis.queueMicrotask !== 'function') {
                globalThis.queueMicrotask = function(callback) {
                    Promise.resolve().then(callback).catch(function(e) {
                        setTimeout(function() { throw e; }, 0);
                    });
                };
            }

            // AbortSignal.timeout (best-effort)
            if (typeof AbortSignal !== 'undefined' && typeof AbortSignal.timeout !== 'function') {
                AbortSignal.timeout = function(ms) {
                    var controller = new AbortController();
                    setTimeout(function() {
                        try { controller.abort(new DOMException('The operation timed out.', 'TimeoutError')); }
                        catch (e) { controller.abort(); }
                    }, ms);
                    return controller.signal;
                };
            }

            // navigator.mediaDevices.getUserMedia fallback (older callback style -> promise)
            if (navigator && !navigator.mediaDevices) {
                navigator.mediaDevices = {};
            }
            if (navigator.mediaDevices && !navigator.mediaDevices.getUserMedia) {
                navigator.mediaDevices.getUserMedia = function(constraints) {
                    var getUserMedia = navigator.getUserMedia || navigator.webkitGetUserMedia || navigator.mozGetUserMedia;
                    if (!getUserMedia) {
                        return Promise.reject(new Error('getUserMedia is not supported in this browser'));
                    }
                    return new Promise(function(resolve, reject) {
                        getUserMedia.call(navigator, constraints, resolve, reject);
                    });
                };
            }

            // Ensure navigator.mediaDevices.enumerateDevices exists (some WebKit builds)
            if (navigator.mediaDevices && !navigator.mediaDevices.enumerateDevices) {
                navigator.mediaDevices.enumerateDevices = function() { return Promise.resolve([]); };
            }

            // Basic error reporting to native console (helps diagnose WA Web boot failures).
            try {
                window.addEventListener('error', function(e) {
                    var msg = (e && e.message) ? e.message : String(e);
                    console.log('[WhatsAppWrapper] window.error: ' + msg);
                });
                window.addEventListener('unhandledrejection', function(e) {
                    var reason = e && e.reason ? (e.reason.message || String(e.reason)) : 'unknown';
                    console.log('[WhatsAppWrapper] unhandledrejection: ' + reason);
                });
            } catch (e) {}

            console.log('[WhatsAppWrapper] Polyfills applied');
        })();
        """
        return WKUserScript(source: js, injectionTime: .atDocumentStart, forMainFrameOnly: false)
    }

    /// Ensure viewport is sane for the iPhone XS form factor.
    private static func makeViewportUserScript() -> WKUserScript {
        let js = """
        (function() {
            function applyViewport() {
                try {
                    var content = 'width=device-width, initial-scale=1.0, minimum-scale=0.1, maximum-scale=5.0, user-scalable=yes, viewport-fit=cover';
                    var meta = document.querySelector('meta[name="viewport"]');
                    if (!meta) {
                        meta = document.createElement('meta');
                        meta.name = 'viewport';
                        (document.head || document.documentElement).appendChild(meta);
                    }
                    meta.setAttribute('content', content);
                } catch (e) {
                    console.log('[WhatsAppWrapper] viewport error', e);
                }
            }
            applyViewport();
            document.addEventListener('DOMContentLoaded', applyViewport);
            window.addEventListener('load', applyViewport);
        })();
        """
        return WKUserScript(source: js, injectionTime: .atDocumentEnd, forMainFrameOnly: true)
    }

    /// CSS/DOM adaptations to make the WhatsApp Web desktop UI usable on iPhone XS (375x812pt).
    private static func makeMobileAdaptationUserScript() -> WKUserScript {
        let js = """
        (function() {
            'use strict';
            if (window.__waMobileAdaptationApplied) return;
            window.__waMobileAdaptationApplied = true;

            var STYLE_ID = 'wa-mobile-adaptation-style';
            function injectStyle() {
                if (document.getElementById(STYLE_ID)) return;
                var style = document.createElement('style');
                style.id = STYLE_ID;
                style.textContent = `
                    :root {
                        --wa-safe-top: env(safe-area-inset-top, 0px);
                        --wa-safe-bottom: env(safe-area-inset-bottom, 0px);
                        --wa-safe-left: env(safe-area-inset-left, 0px);
                        --wa-safe-right: env(safe-area-inset-right, 0px);
                    }

                    html, body {
                        width: 100% !important;
                        min-width: 100% !important;
                        height: 100% !important;
                        margin: 0 !important;
                        padding: 0 !important;
                        overflow: hidden !important;
                        -webkit-text-size-adjust: 100% !important;
                        background: #111b21 !important;
                    }

                    /* Make the app fill the screen instead of the desktop centered layout */
                    body > div#app,
                    #app {
                        width: 100vw !important;
                        min-width: 100vw !important;
                        max-width: 100vw !important;
                        height: 100% !important;
                        min-height: 100% !important;
                        top: 0 !important;
                        left: 0 !important;
                        position: fixed !important;
                        overflow: hidden !important;
                    }

                    /* WhatsApp wraps content in these containers on web */
                    #app > div,
                    #app > div > div,
                    #app .app-wrapper-web,
                    div[class*="app-wrapper-web"] {
                        width: 100vw !important;
                        min-width: 100vw !important;
                        max-width: 100vw !important;
                        height: 100% !important;
                        min-height: 100% !important;
                        margin: 0 !important;
                        top: 0 !important;
                    }

                    /* Remove the decorative green/yellow top bar background on desktop web */
                    #app > div::after,
                    .app-wrapper-web::after {
                        display: none !important;
                    }

                    /* The main two-panel layout: adapt for a narrow phone screen.
                       WhatsApp Web renders a left chat list (#side) and right chat pane (#main).
                       We make each pane full-width and allow horizontal paging between them. */
                    #app div[tabindex="-1"] {
                        min-width: 0 !important;
                    }

                    .two, ._aigs, [data-testid="conversation-panel-wrapper"] {
                        min-width: 0 !important;
                    }

                    /* General: allow panels to shrink */
                    #app div[role="application"],
                    #app div[role="application"] > div,
                    #app div[role="application"] > div > div {
                        min-width: 0 !important;
                        max-width: 100vw !important;
                    }

                    /* Left chat list panel: full width on phone */
                    #side, [data-testid="chatlist-panel"] {
                        min-width: 0 !important;
                        max-width: 100vw !important;
                        flex: 0 0 100vw !important;
                        width: 100vw !important;
                        height: 100% !important;
                    }

                    /* Right conversation panel: full width on phone */
                    #main, [data-testid="conversation-panel-wrapper"] {
                        min-width: 0 !important;
                        max-width: 100vw !important;
                        width: 100vw !important;
                        flex: 0 0 100vw !important;
                        height: 100% !important;
                    }

                    /* Main two-pane row: horizontal snap paging (no tiny horizontal scrolling). */
                    #app > div > div > div[tabindex="-1"] {
                        display: flex !important;
                        flex-direction: row !important;
                        width: 100vw !important;
                        min-width: 100vw !important;
                        max-width: 100vw !important;
                        overflow-x: auto !important;
                        overflow-y: hidden !important;
                        -webkit-overflow-scrolling: touch !important;
                        scroll-snap-type: x mandatory !important;
                    }
                    #side, #main {
                        scroll-snap-align: start !important;
                    }

                    /* Better touch targets */
                    button, [role="button"] {
                        min-height: 36px;
                        touch-action: manipulation;
                    }

                    /* Message input/footer should respect safe area */
                    footer, [data-testid="conversation-compose-box-input"] {
                        padding-bottom: calc(4px + var(--wa-safe-bottom)) !important;
                    }

                    /* Header safe area padding */
                    header {
                        padding-top: max(0px, calc(var(--wa-safe-top) - 10px)) !important;
                    }

                    /* Make images/videos responsive */
                    img, video {
                        max-width: 100% !important;
                        height: auto;
                    }

                    /* Call UI: ensure call overlay fits screen */
                    div[data-animate-modal-popup="true"],
                    div[role="dialog"] {
                        max-width: 100vw !important;
                        max-height: 100vh !important;
                    }

                    /* Hide the "Use WhatsApp on your phone" landing download prompts when possible */
                    a[href*="whatsapp.com/download"] {
                        display: none !important;
                    }

                    /* Landing/QR screen adjustments */
                    .landing-wrapper, [data-testid="intro-md-beta-logo-dark"], [data-testid="intro-md-beta-logo-light"] {
                        max-width: 100vw !important;
                    }

                    /* Keep QR code readable */
                    canvas[aria-label*="Scan"], canvas[aria-label*="QR"] {
                        max-width: 72vw !important;
                        max-height: 72vw !important;
                        width: auto !important;
                        height: auto !important;
                    }

                    /* Make dropdowns/popovers fit */
                    span[data-testid="menu"], div[role="application"] ul, div[role="menu"] {
                        max-width: 90vw !important;
                    }

                    /* Avoid giant desktop paddings */
                    ._alyo, ._al_c {
                        padding-left: 8px !important;
                        padding-right: 8px !important;
                    }

                    /* Text sizing sanity for readability */
                    body, button, input, textarea {
                        font-size: 16px;
                    }
                `;
                (document.head || document.documentElement).appendChild(style);
            }

            function applyLayoutFix() {
                try {
                    // Force the top-level app node to viewport dimensions
                    var app = document.getElementById('app');
                    if (app) {
                        app.style.width = '100vw';
                        app.style.minWidth = '100vw';
                        app.style.maxWidth = '100vw';
                        app.style.height = window.innerHeight + 'px';
                    }

                    // WhatsApp uses a fixed height layout; keep it synced with visual viewport.
                    var vh = (window.visualViewport ? window.visualViewport.height : window.innerHeight);
                    document.documentElement.style.setProperty('--wa-vh', vh + 'px');
                    if (app) {
                        app.style.height = vh + 'px';
                    }

                    // When in a narrow viewport, try to show only the relevant pane.
                    var isNarrow = window.innerWidth < 900;
                    if (!isNarrow) return;

                    var side = document.getElementById('side');
                    var main = document.getElementById('main');

                    // Heuristic: if main panel exists and looks active, hide side panel width pressure.
                    if (side && main) {
                        var mainRect = main.getBoundingClientRect();
                        var sideRect = side.getBoundingClientRect();
                        var mainVisible = mainRect.width > 100 && mainRect.right > 0 && mainRect.left < window.innerWidth;
                        var sideVisible = sideRect.width > 100 && sideRect.right > 0 && sideRect.left < window.innerWidth;

                        // If both are squeezed side-by-side, prefer main when it has content visible.
                        if (mainVisible && sideVisible && (sideRect.width + mainRect.width) > window.innerWidth + 10) {
                            // Let the container scroll horizontally so user can reach chat list by swiping.
                            // This preserves access to both panes without breaking WA's internal state.
                            var container = app && app.querySelector('div[tabindex="-1"]');
                            if (container) {
                                container.style.overflowX = 'auto';
                                container.style.webkitOverflowScrolling = 'touch';
                            }
                        }
                    }
                } catch (e) {
                    console.log('[WhatsAppWrapper] layout fix error', e);
                }
            }

            function setup() {
                injectStyle();
                applyLayoutFix();

                // Re-apply on resize/orientation/viewport changes (important for keyboard & calls).
                window.addEventListener('resize', applyLayoutFix);
                window.addEventListener('orientationchange', function() {
                    setTimeout(applyLayoutFix, 100);
                    setTimeout(applyLayoutFix, 400);
                });
                if (window.visualViewport) {
                    window.visualViewport.addEventListener('resize', applyLayoutFix);
                    window.visualViewport.addEventListener('scroll', applyLayoutFix);
                }

                // Observe DOM changes because WhatsApp is a SPA.
                var observer = new MutationObserver(function() {
                    // Debounce-ish via rAF flag
                    if (setup._pending) return;
                    setup._pending = true;
                    requestAnimationFrame(function() {
                        setup._pending = false;
                        injectStyle();
                        applyLayoutFix();
                    });
                });
                observer.observe(document.documentElement || document.body, { childList: true, subtree: true, attributes: false });

                console.log('[WhatsAppWrapper] Mobile adaptation applied');
            }

            if (document.readyState === 'loading') {
                document.addEventListener('DOMContentLoaded', setup);
            } else {
                setup();
            }
            window.addEventListener('load', function() {
                injectStyle();
                applyLayoutFix();
                setTimeout(applyLayoutFix, 500);
                setTimeout(applyLayoutFix, 1500);
            });
        })();
        """
        return WKUserScript(source: js, injectionTime: .atDocumentEnd, forMainFrameOnly: true)
    }

    // MARK: - Navigation Helpers

    private func isAllowedWhatsAppURL(_ url: URL) -> Bool {
        guard let host = url.host?.lowercased() else { return false }
        // Allow WhatsApp web domains and common auth/cdn dependencies used by WA Web.
        let allowedHosts = [
            "web.whatsapp.com",
            "whatsapp.com",
            "www.whatsapp.com",
            "static.whatsapp.net",
            "mmg.whatsapp.net",
            "pps.whatsapp.net",
            "graph.whatsapp.com",
            "crashlogs.whatsapp.net",
            "dit.whatsapp.net"
        ]
        if allowedHosts.contains(host) { return true }
        if host.hasSuffix(".whatsapp.com") || host.hasSuffix(".whatsapp.net") { return true }
        // Allow blob/data/about for internal webview use.
        if ["blob", "data", "about"].contains(url.scheme?.lowercased() ?? "") { return true }
        return false
    }

    private func openExternally(_ url: URL) {
        DispatchQueue.main.async {
            UIApplication.shared.open(url, options: [:], completionHandler: nil)
        }
    }

    private func presentAlert(title: String, message: String) {
        DispatchQueue.main.async {
            let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "OK", style: .default))
            self.present(alert, animated: true)
        }
    }
}

// MARK: - WKNavigationDelegate

extension ViewController: WKNavigationDelegate {

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        updateProgress(0.05)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        updateProgress(1.0)
        webView.scrollView.refreshControl?.endRefreshing()
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        updateProgress(1.0)
        webView.scrollView.refreshControl?.endRefreshing()
        let nsError = error as NSError
        // Ignore cancelled loads (common during redirects).
        if nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled { return }
        print("[WhatsAppWrapper] Navigation failed: \(error.localizedDescription)")
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        updateProgress(1.0)
        webView.scrollView.refreshControl?.endRefreshing()
        let nsError = error as NSError
        if nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled { return }
        print("[WhatsAppWrapper] Provisional navigation failed: \(error.localizedDescription)")
        presentAlert(title: "Unable to Load", message: "WhatsApp Web could not be loaded. Please check your connection and try again.\n\n\(error.localizedDescription)")
    }

    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction,
        decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
    ) {
        guard let url = navigationAction.request.url else {
            decisionHandler(.allow)
            return
        }

        let scheme = (url.scheme ?? "").lowercased()

        // Handle special schemes externally.
        if ["tel", "mailto", "sms", "facetime", "facetime-audio"].contains(scheme) {
            openExternally(url)
            decisionHandler(.cancel)
            return
        }

        // Handle whatsapp deep links externally (but not web.whatsapp.com https).
        if scheme == "whatsapp" {
            openExternally(url)
            decisionHandler(.cancel)
            return
        }

        // Allow about/blank/data/blob and normal http(s).
        if ["about", "blank", "data", "blob", "srcdoc"].contains(scheme) {
            decisionHandler(.allow)
            return
        }

        guard ["http", "https"].contains(scheme) else {
            // Unknown scheme - try to open externally.
            if UIApplication.shared.canOpenURL(url) {
                openExternally(url)
                decisionHandler(.cancel)
            } else {
                decisionHandler(.allow)
            }
            return
        }

        // Allow WhatsApp domains inside the webview.
        if isAllowedWhatsAppURL(url) {
            decisionHandler(.allow)
            return
        }

        // For target=_blank or non-WhatsApp links, open externally in Safari.
        if navigationAction.targetFrame == nil || !isAllowedWhatsAppURL(url) {
            openExternally(url)
            decisionHandler(.cancel)
            return
        }

        decisionHandler(.allow)
    }

    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationResponse: WKNavigationResponse,
        decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void
    ) {
        decisionHandler(.allow)
    }

    func webView(_ webView: WKWebView, didReceive challenge: URLAuthenticationChallenge, completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        // Default handling; do not trust invalid certs.
        completionHandler(.performDefaultHandling, nil)
    }

    // NOTE: Media capture/orientation permission delegate APIs are iOS 15+.
    // This project targets iOS 14.0+ (including 14.5.1), so those APIs are intentionally omitted.
}

// MARK: - WKUIDelegate

extension ViewController: WKUIDelegate {

    /// Handle JavaScript alert().
    func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping () -> Void) {
        let alert = UIAlertController(title: nil, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "OK", style: .default, handler: { _ in completionHandler() }))
        present(alert, animated: true)
    }

    /// Handle JavaScript confirm().
    func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping (Bool) -> Void) {
        let alert = UIAlertController(title: nil, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel, handler: { _ in completionHandler(false) }))
        alert.addAction(UIAlertAction(title: "OK", style: .default, handler: { _ in completionHandler(true) }))
        present(alert, animated: true)
    }

    /// Handle JavaScript prompt().
    func webView(_ webView: WKWebView, runJavaScriptTextInputPanelWithPrompt prompt: String, defaultText: String?, initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping (String?) -> Void) {
        let alert = UIAlertController(title: nil, message: prompt, preferredStyle: .alert)
        alert.addTextField { textField in
            textField.text = defaultText
        }
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel, handler: { _ in completionHandler(nil) }))
        alert.addAction(UIAlertAction(title: "OK", style: .default, handler: { _ in
            completionHandler(alert.textFields?.first?.text)
        }))
        present(alert, animated: true)
    }

    /// Handle window.open() / target=_blank by loading in same webview when appropriate.
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        guard let url = navigationAction.request.url else { return nil }
        if isAllowedWhatsAppURL(url) {
            // Load inside the existing webview to preserve session/call state.
            if navigationAction.targetFrame == nil || !(navigationAction.targetFrame?.isMainFrame ?? false) {
                webView.load(URLRequest(url: url))
            }
        } else {
            openExternally(url)
        }
        return nil
    }

    // Intentionally no iOS 15+ / iOS 18+ WKUIDelegate file-picker APIs.
    // This keeps the code compatible with a strict iOS 14.0 deployment target.
}

// MARK: - WKScriptMessageHandler

extension ViewController: WKScriptMessageHandler {
    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.name == "iosBridge" else { return }
        // Reserved for future JS -> native messages (logging, etc.).
        print("[WhatsAppWrapper] JS message: \(message.body)")
    }
}

