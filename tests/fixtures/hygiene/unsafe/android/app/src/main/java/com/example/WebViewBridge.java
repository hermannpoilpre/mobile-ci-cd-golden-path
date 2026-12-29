package com.example;

final class WebViewBridge {
    void enableInspection(android.webkit.WebView webView) {
        webView.setWebContentsDebuggingEnabled(true);
    }
}
