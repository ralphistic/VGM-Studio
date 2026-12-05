import Foundation
import AVFoundation
import os

// The emulator is owned by this object. All access is serialized with the render callback.
// Seeking is performed while the engine is paused, never concurrently with gme_play.
final class LiveAudio {
    private let engine = AVAudioEngine()
    private let lock = NSLock()
    private var emu: OpaquePointer
    private let sourceData: Data
    private let seekQueue = DispatchQueue(label:"vgm.seek",qos:.userInitiated)
    private var seekGeneration = 0
    private var node: AVAudioSourceNode?
    private var scratch = [Int16](repeating:0,count:8192)
    private var frames = 0
    private var active = false
    private var mask: Int32 = 0
    let limit: Int
    let voices: [String]
    private let spc: SPCPlaybackProfile?
    private let fadeFrame: Int?
    init(data: Data, seconds: Double, spc: SPCPlaybackProfile? = nil) throws {
        var handle: OpaquePointer?
        let error = data.withUnsafeBytes { gme_open_data($0.baseAddress,$0.count,&handle,44100) }
        if let error { throw PlaybackError(message:String(cString:error)) }
        guard let handle else { throw PlaybackError(message:"No emulator") }
        emu = handle
        voices = (0..<gme_voice_count(handle)).map { index in
            gme_voice_name(handle,index).map { String(cString:$0) } ?? "Channel \(index+1)"
        }
        sourceData = data
        limit = max(1,Int((seconds*44100).rounded()))
        self.spc = spc
        self.fadeFrame = spc?.fadeStartSeconds.map { Int(($0 * 44100).rounded()) }
        if spc != nil { gme_set_autoload_playback_limit(handle,0) }
        gme_ignore_silence(handle,1)
        if let error = gme_start_track(handle,0) {
            let message = String(cString:error)
            gme_delete(handle)
            throw PlaybackError(message:message)
        }
        let format = AVAudioFormat(standardFormatWithSampleRate:44100,channels:2)!
        let source = AVAudioSourceNode(format:format) { [weak self] _,_,count,abl in
            let buffers = UnsafeMutableAudioBufferListPointer(abl)
            for b in buffers { if let p=b.mData { memset(p,0,Int(b.mDataByteSize)) } }
            guard let self else { return noErr }
            // Avoid waiting for UI operations on the real-time thread.
            guard self.lock.try() else { return noErr }
            defer { self.lock.unlock() }
            guard self.active else { return noErr }
            let n = min(Int(count),self.limit-self.frames)
            guard n>0 else { self.active=false; return noErr }
            var offset=0
            while offset<n {
                let chunk=min(4096,n-offset)
                let err=self.scratch.withUnsafeMutableBufferPointer {
                    gme_play(self.emu,Int32(chunk*2),$0.baseAddress)
                }
                if err != nil { self.active=false; break }
                if buffers.count>=2, let l=buffers[0].mData?.assumingMemoryBound(to:Float.self), let r=buffers[1].mData?.assumingMemoryBound(to:Float.self) {
                    if let fade = self.fadeFrame, self.frames + offset + chunk > fade {
                        let span = Float(max(1,self.limit-fade-1))
                        for i in 0..<chunk {
                            let frame = self.frames+offset+i
                            let gain = min(1,max(0,Float(self.limit-frame-1)/span)) / 32768
                            l[offset+i] = Float(self.scratch[2*i]) * gain
                            r[offset+i] = Float(self.scratch[2*i+1]) * gain
                        }
                    } else {
                        for i in 0..<chunk { l[offset+i]=Float(self.scratch[2*i])/32768; r[offset+i]=Float(self.scratch[2*i+1])/32768 }
                    }
                }
                offset+=chunk
            }
            self.frames+=offset
            if self.frames>=self.limit { self.active=false }
            return noErr
        }
        node=source
        engine.attach(source)
        engine.connect(source,to:engine.mainMixerNode,format:format)
        engine.prepare()
    }
    deinit { engine.stop(); gme_delete(emu) }
    var position: Double { lock.lock(); defer {lock.unlock()}; return Double(frames)/44100 }
    var playing: Bool { lock.lock(); defer {lock.unlock()}; return active }
    func setMask(_ value:Int32) {
        lock.lock(); defer {lock.unlock()}
        mask=value; gme_mute_voices(emu,value)
    }
    func play() throws {
        if position>=Double(limit)/44100 { try seek(0) }
        if !engine.isRunning { try engine.start() }
        lock.lock(); active=true; lock.unlock()
    }
    func pause() { lock.lock(); active=false; lock.unlock(); engine.pause() }
    func cancelSeek() { lock.lock();seekGeneration += 1;lock.unlock() }
    // Prepare a separate emulator while the current audio keeps rendering. Swap only at a buffer boundary.
    func seekAsync(_ seconds:Double,completion:@escaping (Bool,String?)->Void) {
        let target=min(limit,max(0,Int(seconds*44100)))
        lock.lock();seekGeneration += 1;let token=seekGeneration;lock.unlock()
        let data=sourceData
        seekQueue.async { [weak self] in
            guard let self else{return}
            self.lock.lock();let current=self.seekGeneration==token;self.lock.unlock()
            guard current else{return}
            var candidate:OpaquePointer?
            let openError=data.withUnsafeBytes {gme_open_data($0.baseAddress,$0.count,&candidate,44100)}
            guard openError==nil,let next=candidate else {DispatchQueue.main.async{completion(false,"Unable to prepare seek")};return}
            if self.spc != nil { gme_set_autoload_playback_limit(next,0) }
            gme_ignore_silence(next,1)
            let err=gme_start_track(next,0) ?? gme_seek_samples(next,Int32(target*2))
            if let err {let message=String(cString:err);gme_delete(next);DispatchQueue.main.async{completion(false,message)};return}
            self.lock.lock()
            guard self.seekGeneration==token else {self.lock.unlock();gme_delete(next);return}
            gme_mute_voices(next,self.mask)
            let old=self.emu;self.emu=next;self.frames=target
            self.lock.unlock()
            gme_delete(old)
            DispatchQueue.main.async{completion(true,nil)}
        }
    }
    func seek(_ seconds:Double) throws {
        cancelSeek()
        let resume=playing
        pause()
        let target=min(limit,max(0,Int(seconds*44100)))
        lock.lock()
        let err=gme_seek_samples(emu,Int32(target*2))
        let message=err.map { String(cString:$0) }
        if message == nil { frames=target; gme_mute_voices(emu,mask) }
        lock.unlock()
        if let message { throw PlaybackError(message:message) }
        if resume { try play() }
    }
}
