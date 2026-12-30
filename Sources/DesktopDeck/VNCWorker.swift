import CoreGraphics
import Foundation
import CVNC
import DeckCore

struct FrameUpdate {
    let patch: PixelPatch
    let sequence: Int
    let refresh: Int
    let time = Date()
}

@MainActor final class Frame {
    private(set) var pixels = Data()
    private(set) var sequence = 0, refresh = 0
    private(set) var time = Date.distantPast
    private(set) var damage = CGRect.zero
    let width: Int, height: Int
    let textures = FrameTextures()

    init(_ patch: PixelPatch) { width = patch.width; height = patch.height }
    func apply(_ update: FrameUpdate) {
        update.patch.apply(to: &pixels)
        sequence = update.sequence
        refresh = update.refresh
        damage = update.patch.rect
        time = update.time
    }
}
final class VNCWorker: @unchecked Sendable {
    typealias Event = VNCEvent
    private static let decoders = DispatchGroup()
    // Only on application exit. Workers can release on the old socket without
    // callbacks to the main thread. All sessions share one shutdown deadline.
    static func finishShutdown() {
        _ = decoders.wait(timeout: .now() + .milliseconds(300))
    }
    private let lock = NSLock()
    private var queue = VNCEventQueue()
    private var cancelled = false, connected = false, pendingFrame = false, pendingClipboard = false
    private var interval: Double=0.1
    private var handle: OpaquePointer?
    var onFrame: ((FrameUpdate)->Void)?
    var onConnected: (()->Void)?
    var onClosed: ((Bool,Bool)->Void)?
    var onResizeResult: ((Int)->Void)?
    var onClipboard: ((String)->Void)?
    var onClipboardSent: ((Int)->Void)?
    var receivedBytes: UInt64? {
        lock.lock(); defer { lock.unlock() }
        var total: UInt64=0
        guard let handle, !cancelled, deck_vnc_received_bytes(handle,&total) != 0 else {return nil}
        return total
    }
    private func wakeLocked() { if let handle { deck_vnc_wake(handle) } }
    @discardableResult func enqueue(_ event: Event) -> Bool { enqueueBatch([event]) }
    func enqueueBatch(_ commands: [Event]) -> Bool {
        lock.withLock {
            let wake = queue.isEmpty
            guard !cancelled, queue.append(commands) else { return false }
            if wake { wakeLocked() }
            return true
        }
    }
    func setFPS(_ fps: Double) {
        lock.lock(); defer {lock.unlock()}
        let next=1/max(fps,1.0/60)
        if interval != next {interval=next;wakeLocked()}
    }
    func stop() {
        lock.withLock {
            guard !cancelled else { return }
            cancelled = true
            queue = VNCEventQueue()
            guard let handle else { return }
            guard connected else { deck_vnc_interrupt(handle); return }
            // Let the socket owner release only the keys it actually sent.
            // A stalled decoder or write must not hold the tunnel indefinitely.
            wakeLocked()
            DispatchQueue.global().asyncAfter(deadline: .now() + .milliseconds(250)) { [weak self] in
                guard let self else { return }
                self.lock.withLock { if let client = self.handle { deck_vnc_interrupt(client) } }
            }
        }
    }
    private func take() -> (Bool,[Event],Double,Bool,Bool) {
        lock.withLock { (cancelled, queue.drain(), interval, pendingFrame, pendingClipboard) }
    }
    func start(host: String,port: Int,password: String,sshOTP: Bool=false,tunnel: SSHTunnel? = nil) {
        Self.decoders.enter()
        Thread.detachNewThread { [self] in
            defer { Self.decoders.leave() }
            defer { tunnel?.stop() }
            guard let client=deck_vnc_create() else { DispatchQueue.main.async { self.onClosed?(false,false) }; return }
            lock.lock();handle=client;let alreadyCancelled=cancelled;lock.unlock()
            if alreadyCancelled {deck_vnc_interrupt(client)}
            defer { lock.withLock { cancelled = true; handle = nil }; deck_vnc_free(client) }
            let ok=deck_vnc_connect(client,host,Int32(port),password,sshOTP ? 1:0) != 0
            if !ok { let auth=deck_vnc_auth_failed(client) != 0; DispatchQueue.main.async { self.onClosed?(false,auth) }; return }
            lock.withLock { connected = true }
            var wire = VNCInputState()
            DispatchQueue.main.async { self.onConnected?() }
            var lastRequest=ProcessInfo.processInfo.systemUptime
            var sequence=0,valid=true,needsRequest=false
            var size=CGSize.zero
            stream: while valid {
                let (stop,commands,interval,pending,clipboardPending)=take(); if stop { break }
                for event in commands {
                    if lock.withLock({ cancelled }) { break stream }
                    let sent: Int32
                    switch event {
                    case .pointer(let x,let y,let mask): sent=deck_vnc_pointer(client,Int32(x),Int32(y),Int32(mask))
                    case .key(let key,let down): sent=deck_vnc_key(client,key,down ? 1:0)
                    case .quality(let q,let c): sent=deck_vnc_quality(client,Int32(q),Int32(c))
                    case .resize(let w,let h):
                        let result=deck_vnc_resize(client,Int32(w),Int32(h))
                        DispatchQueue.main.async {self.onResizeResult?(Int(result))}
                        sent=result<0 ? 1:result
                    case .refresh(let id):
                        needsRequest=false; lastRequest=ProcessInfo.processInfo.systemUptime
                        sent=deck_vnc_refresh(client,UInt64(id))
                    case .cancelResize: sent=deck_vnc_cancel_resize(client)
                    case .clipboard(let text):
                        let legacy=text.data(using:.isoLatin1)
                        let result=text.withCString {utf8 in
                            if let legacy {return legacy.withUnsafeBytes {deck_vnc_send_clipboard(client,utf8,Int32(text.utf8.count),$0.baseAddress,Int32(legacy.count))}}
                            return deck_vnc_send_clipboard(client,utf8,Int32(text.utf8.count),nil,-1)
                        }
                        DispatchQueue.main.async {self.onClipboardSent?(Int(result))}
                        sent=result<0 ? 1:result
                    }
                    if sent==0 { valid=false; break }
                    wire.record(event)
                }
                if !valid { break }
                // Coalesce damage in the decoder until the UI accepts the prior patch.
                if !pending {
                    let d=deck_vnc_take_damage(client)
                    if d.w>0, d.h>0, let ptr=deck_vnc_pixels(client) {
                        let w=Int(deck_vnc_width(client)),h=Int(deck_vnc_height(client))
                        let bounds=CGRect(x:0,y:0,width:w,height:h)
                        let damage=CGRect(x:Int(d.x),y:Int(d.y),width:Int(d.w),height:Int(d.h))
                        let patch=PixelPatch(source:ptr,width:w,height:h,damage:size==bounds.size ? damage:bounds)
                        size=bounds.size; sequence += 1
                        let update=FrameUpdate(patch:patch,sequence:sequence,refresh:Int(d.refresh))
                        lock.lock();pendingFrame=true;lock.unlock()
                        DispatchQueue.main.async { [self] in
                            onFrame?(update)
                            lock.lock();pendingFrame=false;wakeLocked();lock.unlock()
                        }
                        needsRequest=true
                    }
                }
                var clipboard: UnsafeRawPointer?,length: Int32=0,utf8: Int32=0
                if !clipboardPending,deck_vnc_take_clipboard(client,&clipboard,&length,&utf8) != 0,let clipboard {
                    let data=Data(bytes:clipboard,count:Int(length))
                    if let text=String(data:data,encoding:utf8 != 0 ? .utf8:.isoLatin1) {
                        lock.lock();pendingClipboard=true;lock.unlock()
                        DispatchQueue.main.async {
                            self.onClipboard?(text.trimmingCharacters(in:CharacterSet(charactersIn:"\0")))
                            self.lock.lock();self.pendingClipboard=false;self.wakeLocked();self.lock.unlock()
                        }
                    }
                }
                // Block on the socket and a command pipe. Only the next incremental
                // request waits for the budget. Keyboard, clipboard and EOF stay live.
                var timeout: Int32 = -1
                if needsRequest && !pending {
                    let now=ProcessInfo.processInfo.systemUptime
                    let remaining=lastRequest+interval-now
                    if remaining <= 0 {
                        guard deck_vnc_incremental(client) != 0 else {break}
                        lastRequest=now;needsRequest=false
                    } else {timeout=Int32(ceil(remaining*1000))}
                }
                valid=deck_vnc_poll(client,timeout) != 0
            }
            if valid && lock.withLock({ cancelled }) {
                for release in wire.releases {
                    switch release {
                    case .key(let key, _): _ = deck_vnc_key(client, key, 0)
                    case .pointer(let x, let y, _): _ = deck_vnc_pointer(client, Int32(x), Int32(y), 0)
                    default: break
                    }
                }
            }
            DispatchQueue.main.async { self.onClosed?(true,false) }
        }
    }
}
