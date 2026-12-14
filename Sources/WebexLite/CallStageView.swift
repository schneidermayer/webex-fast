import AppKit
import SwiftUI
import WebKit
import WebexCore

struct CallMiniBar: View {
    let store: AppStore
    let call: CallSession

    var body: some View {
        HStack(spacing: 12) {
            Circle().fill(.green).frame(width: 8, height: 8)
            Text(call.title).font(.subheadline.bold())
            Text(call.startedAt, style: .timer).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            Spacer()
            Button { store.toggleMute() } label: {
                Image(systemName: call.isMuted ? "mic.slash.fill" : "mic.fill")
            }
            Button { store.toggleVideo() } label: {
                Image(systemName: call.isVideoOn ? "video.fill" : "video.slash.fill")
            }
            Button("Expand") { store.isCallMinimized = false }
            Button("Leave", role: .destructive) { Task { await store.endCall() } }
        }
        .buttonStyle(.bordered)
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(.green.opacity(0.12))
    }
}

struct CallStageView: View {
    let store: AppStore
    let call: CallSession

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Circle().fill(.green).frame(width: 8, height: 8)
                Text(call.title).font(.headline)
                Text(call.startedAt, style: .timer)
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                Spacer()
                if let url = call.webLink {
                    Button { NSWorkspace.shared.open(url) } label: {
                        Label("Open in Browser", systemImage: "safari")
                    }
                    .buttonStyle(.borderless)
                }
                Button { store.isCallMinimized = true } label: {
                    Label("Back to Chat", systemImage: "chevron.down")
                }
                .buttonStyle(.bordered)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)

            Divider()

            ZStack {
                Color.black.opacity(0.92)
                if call.webLink != nil {
                    CallWebView(
                        webLink: call.webLink,
                        isMuted: call.isMuted,
                        isVideoOn: call.isVideoOn,
                        isScreenSharing: call.isScreenSharing
                    )
                } else {
                    VStack(spacing: 12) {
                        CallWebView(
                            webLink: nil,
                            isMuted: call.isMuted,
                            isVideoOn: call.isVideoOn,
                            isScreenSharing: call.isScreenSharing
                        )
                        .frame(maxHeight: call.isVideoOn || call.isScreenSharing ? 340 : 64)
                        .clipShape(RoundedRectangle(cornerRadius: 10))

                        participantGrid
                    }
                    .padding(16)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            Divider()
            controlsBar
        }
    }

    private var participantGrid: some View {
        let cols = [GridItem(.adaptive(minimum: 180), spacing: 12)]
        return LazyVGrid(columns: cols, spacing: 12) {
            ForEach(call.participants) { p in
                VStack(spacing: 8) {
                    ZStack {
                        Circle()
                            .fill(p.isSelf ? Color.accentColor.opacity(0.35) : Color.white.opacity(0.14))
                            .frame(width: 56, height: 56)
                        Text(p.name.split(separator: " ").prefix(2).compactMap(\.first).map(String.init).joined().uppercased())
                            .font(.title3.bold())
                            .foregroundStyle(.white)
                    }
                    .overlay(
                        Circle().stroke(p.isSpeaking ? Color.green : .clear, lineWidth: 3)
                    )

                    HStack(spacing: 6) {
                        Text(p.isSelf ? "\(p.name) (You)" : p.name)
                            .font(.caption.bold())
                            .foregroundStyle(.white)
                            .lineLimit(1)
                        if p.isMuted {
                            Image(systemName: "mic.slash.fill").font(.caption2).foregroundStyle(.red)
                        }
                        if p.isSelf && call.isHandRaised {
                            Image(systemName: "hand.raised.fill").font(.caption2).foregroundStyle(.yellow)
                        }
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 16)
                .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
            }
        }
    }

    private var controlsBar: some View {
        HStack(spacing: 14) {
            Spacer()
            controlButton(
                title: call.isMuted ? "Unmute" : "Mute",
                icon: call.isMuted ? "mic.slash.fill" : "mic.fill",
                active: call.isMuted,
                tint: .red
            ) { store.toggleMute() }

            controlButton(
                title: call.isVideoOn ? "Stop Video" : "Start Video",
                icon: call.isVideoOn ? "video.fill" : "video.slash.fill",
                active: call.isVideoOn,
                tint: .accentColor
            ) { store.toggleVideo() }

            controlButton(
                title: call.isScreenSharing ? "Stop Share" : "Share",
                icon: "rectangle.inset.filled.and.person.filled",
                active: call.isScreenSharing,
                tint: .green
            ) { store.toggleScreenShare() }

            controlButton(
                title: "Hand",
                icon: "hand.raised.fill",
                active: call.isHandRaised,
                tint: .yellow
            ) { store.toggleHandRaise() }

            Button(role: .destructive) {
                Task { await store.endCall() }
            } label: {
                Label("Leave", systemImage: "phone.down.fill")
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
            }
            .buttonStyle(.borderedProminent)
            .tint(.red)
            Spacer()
        }
        .padding(.vertical, 12)
        .background(.background)
    }

    private func controlButton(title: String, icon: String, active: Bool, tint: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 4) {
                Image(systemName: icon).font(.system(size: 16))
                Text(title).font(.caption2)
            }
            .frame(width: 72, height: 46)
            .background(active ? tint.opacity(0.22) : Color.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 8))
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Lazy WebKit WebRTC Engine

private struct CallWebView: NSViewRepresentable {
    let webLink: URL?
    let isMuted: Bool
    let isVideoOn: Bool
    let isScreenSharing: Bool

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.mediaTypesRequiringUserActionForPlayback = []
        let webView = WKWebView(frame: .zero, configuration: config)
        webView.uiDelegate = context.coordinator
        webView.setValue(false, forKey: "drawsBackground")

        if let webLink {
            webView.load(URLRequest(url: webLink))
        } else {
            webView.loadHTMLString(Self.loopbackHTML(video: isVideoOn), baseURL: nil)
        }
        return webView
    }

    func updateNSView(_ webView: WKWebView, context: Context) {
        guard webLink == nil else { return }
        let js = "window.syncState?.(\(isMuted), \(isVideoOn), \(isScreenSharing));"
        webView.evaluateJavaScript(js, completionHandler: nil)
    }

    static func dismantleNSView(_ webView: WKWebView, coordinator: Coordinator) {
        webView.evaluateJavaScript("window.stopCall?.();", completionHandler: nil)
        webView.loadHTMLString("", baseURL: nil)
    }

    final class Coordinator: NSObject, WKUIDelegate {
        func webView(
            _ webView: WKWebView,
            requestMediaCapturePermissionFor origin: WKSecurityOrigin,
            initiatedByFrame frame: WKFrameInfo,
            type: WKMediaCaptureType,
            decisionHandler: @escaping @MainActor (WKPermissionDecision) -> Void
        ) {
            decisionHandler(.grant)
        }
    }

    private static func loopbackHTML(video: Bool) -> String {
        """
        <!doctype html><html><head><style>
        html,body{margin:0;height:100%;background:#111;color:#ddd;font:12px -apple-system,sans-serif;display:flex;align-items:center;justify-content:center;overflow:hidden}
        #wrap{position:relative;width:100%;height:100%;display:flex;align-items:center;justify-content:center}
        video{width:100%;height:100%;object-fit:cover;display:none}
        #badge{position:absolute;bottom:8px;left:10px;background:rgba(0,0,0,.6);padding:4px 8px;border-radius:6px}
        </style></head><body><div id="wrap">
        <video id="remote" autoplay playsinline muted></video>
        <div id="badge">WebRTC ready</div>
        </div><script>
        let pc1, pc2, stream, screenStream, muted = false, videoOn = \(video ? "true" : "false"), sharing = false;
        const videoEl = document.getElementById('remote');
        const badge = document.getElementById('badge');

        async function startLoopback() {
          try {
            stream = await navigator.mediaDevices.getUserMedia({ audio: true, video: videoOn });
            badge.textContent = 'WebRTC loopback connected (live device)';
          } catch {
            const c = document.createElement('canvas'); c.width = 640; c.height = 360;
            const ctx = c.getContext('2d');
            setInterval(() => {
              ctx.fillStyle = '#18222f'; ctx.fillRect(0, 0, c.width, c.height);
              ctx.fillStyle = '#4da3ff'; ctx.font = '600 22px -apple-system';
              ctx.fillText('webex-lite WebRTC Loopback', 170, 175);
              ctx.fillStyle = '#8fa6bf'; ctx.font = '14px -apple-system';
              ctx.fillText(new Date().toLocaleTimeString(), 280, 205);
            }, 500);
            stream = c.captureStream(15);
            badge.textContent = 'WebRTC loopback connected (synthetic stream)';
          }
          pc1 = new RTCPeerConnection(); pc2 = new RTCPeerConnection();
          pc1.onicecandidate = e => e.candidate && pc2.addIceCandidate(e.candidate);
          pc2.onicecandidate = e => e.candidate && pc1.addIceCandidate(e.candidate);
          pc2.ontrack = e => { videoEl.srcObject = e.streams[0]; updateVisibility(); };
          stream.getTracks().forEach(t => pc1.addTrack(t, stream));
          const offer = await pc1.createOffer();
          await pc1.setLocalDescription(offer);
          await pc2.setRemoteDescription(offer);
          const answer = await pc2.createAnswer();
          await pc2.setLocalDescription(answer);
          await pc1.setRemoteDescription(answer);
          updateVisibility();
        }

        function updateVisibility() {
          videoEl.style.display = (videoOn || sharing) ? 'block' : 'none';
          if (stream) {
            stream.getAudioTracks().forEach(t => t.enabled = !muted);
            stream.getVideoTracks().forEach(t => t.enabled = videoOn);
          }
        }

        window.syncState = async (m, v, s) => {
          muted = m; videoOn = v;
          if (s && !sharing && navigator.mediaDevices?.getDisplayMedia) {
            try {
              screenStream = await navigator.mediaDevices.getDisplayMedia({ video: true });
              videoEl.srcObject = screenStream;
              sharing = true;
              badge.textContent = 'Sharing screen';
            } catch { sharing = false; }
          } else if (!s && sharing) {
            screenStream?.getTracks().forEach(t => t.stop());
            screenStream = null; sharing = false;
            badge.textContent = 'WebRTC loopback connected';
          }
          updateVisibility();
        };

        window.stopCall = () => {
          stream?.getTracks().forEach(t => t.stop());
          screenStream?.getTracks().forEach(t => t.stop());
          pc1?.close(); pc2?.close();
        };

        startLoopback();
        </script></body></html>
        """
    }
}
