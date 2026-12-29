import MetalKit
import SwiftUI

/// A round drop of glass with the logo's wave moving inside. It rises with a
/// voice, flows while the AI thinks, and runs while it acts.
struct Presence: View {
    let phase: Agent.Phase
    let level: () -> Double
    var rate = 60
    /// From 0 to 1: how much it holds still as an even circle.
    var calm = 0.0
    var tug: Tug?
    static let size: CGFloat = 46

    var body: some View {
        Light(phase: phase, level: level, calm: calm, rate: rate, tug: tug)
            // Room for the drop to swell and for its soft shadow.
            .frame(width: Self.size * 1.5, height: Self.size * 1.5)
            .padding(-Self.size * 0.25)
            .accessibilityHidden(true)
    }
}

/// How the pointer pulls at the drop. The drop looks at it for every picture.
final class Tug {
    var pull = CGSize.zero, held = false, over = false
}

private struct Light: NSViewRepresentable {
    let phase: Agent.Phase
    let level: () -> Double
    let calm: Double
    let rate: Int
    let tug: Tug?

    func makeCoordinator() -> Renderer? { Renderer.make() }
    func makeNSView(context: Context) -> MTKView {
        let view = MTKView(frame: .zero, device: context.coordinator?.device)
        view.delegate = context.coordinator
        view.colorPixelFormat = .bgra8Unorm
        view.clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        view.layer?.isOpaque = false
        view.preferredFramesPerSecond = rate
        return view
    }
    func updateNSView(_ view: MTKView, context: Context) {
        guard let renderer = context.coordinator else { return }
        renderer.rate = rate
        renderer.level = level
        renderer.calm = Float(calm)
        renderer.aim(phase)
        let still = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        // Without motion it's only drawn now and then, and would stop half way.
        renderer.tug = still ? nil : tug
        renderer.updateRate(view, at: CACurrentMediaTime())
        view.isPaused = still
        view.enableSetNeedsDisplay = still
        if still { view.needsDisplay = true }
    }
}

/// Follows the pointer closely, and swings back like jelly once it's let go.
struct Stretch {
    var at = SIMD2<Float>(0, 0), speed = SIMD2<Float>(0, 0)
    /// The harder it's pulled, the less it gives. There is less room up and down.
    static func reach(_ pull: CGSize) -> SIMD2<Float> {
        let far = hypot(pull.width, pull.height)
        guard far > 0 else { return .zero }
        let give = far / (far + 45) / far
        return SIMD2(Float(pull.width * give), Float(pull.height * give) * 0.6)
    }
    mutating func go(to goal: SIMD2<Float>, held: Bool, for time: Float) {
        guard at != goal || speed != .zero else { return }
        let stiff: Float = held ? 900 : 330, damp: Float = held ? 44 : 9.5
        var left = min(time, 0.1)
        // Small steps, or a stiff spring would fly apart.
        while left > 0 {
            let step = min(left, 0.004)
            speed += ((goal - at) * stiff - speed * damp) * step
            at += speed * step
            left -= step
        }
        if !held, goal == .zero, (at * at).sum() < 1e-6, (speed * speed).sum() < 1e-4 { (at, speed) = (.zero, .zero) }
    }
}

/// Wait through short pauses between words.
struct FrameRate {
    private var quiet: Double?

    mutating func frames(at now: Double, rate: Int, listening: Bool, level: Float, settled: Bool) -> Int {
        guard rate == 60, listening, level == 0, settled else {
            quiet = nil
            return rate
        }
        let since = quiet ?? now
        quiet = since
        return now - since >= 1 ? 30 : rate
    }
}

final class Renderer: NSObject, MTKViewDelegate {
    /// Must match `Values` in the shader.
    private struct Values {
        var time: Float = 0
        var warmth: Float = 1
        var light: Float = 1
        var swell: Float = 0
        var sway: Float = 1
        /// How far it's stretched, across and down. 1 is as far as it goes.
        var pullX: Float = 0, pullY: Float = 0
    }
    weak var tug: Tug?
    private var stretch = Stretch()
    private var frames = FrameRate()
    var rate = 60

    func updateRate(_ view: MTKView, at now: Double) {
        let settled = tug?.over != true && tug?.held != true && (tug?.pull ?? .zero) == .zero
            && stretch.at == .zero && stretch.speed == .zero
        let next = frames.frames(at: now, rate: rate, listening: listening, level: goal.swell, settled: settled)
        if view.preferredFramesPerSecond != next { view.preferredFramesPerSecond = next }
    }

    let device: MTLDevice
    var level: () -> Double = { 0 }
    var calm: Float = 0
    /// With this the edge has no waves.
    private static let round: Float = -0.35
    private let queue: MTLCommandQueue
    private let pipeline: MTLRenderPipelineState
    private var values = Renderer.latest, goal = Values()
    /// The next one starts where the last one was, so that one drop can take over
    /// from another without a jump.
    private static var latest = Values()
    private var pace: Float = 1, goalPace: Float = 1
    private var listening = false
    private var last = CACurrentMediaTime()
    /// One clock for all of them, so that two drops always have the same waves.
    private static var clock: (time: Float, at: Double) = (0, CACurrentMediaTime())

    private static let shared: (MTLDevice, MTLRenderPipelineState)? = {
        guard let device = MTLCreateSystemDefaultDevice(),
              let library = build(device)
        else { return nil }
        let form = MTLRenderPipelineDescriptor()
        form.vertexFunction = library.makeFunction(name: "corners")
        form.fragmentFunction = library.makeFunction(name: "flow")
        let color = form.colorAttachments[0]!
        color.pixelFormat = .bgra8Unorm
        color.isBlendingEnabled = true
        color.sourceRGBBlendFactor = .one
        color.sourceAlphaBlendFactor = .one
        color.destinationRGBBlendFactor = .oneMinusSourceAlpha
        color.destinationAlphaBlendFactor = .oneMinusSourceAlpha
        guard let pipeline = try? device.makeRenderPipelineState(descriptor: form) else { return nil }
        return (device, pipeline)
    }()

    private static func build(_ device: MTLDevice) -> MTLLibrary? {
        do {
            return try device.makeLibrary(source: shader, options: nil)
        } catch {
            NSLog("The light can't be drawn: \(error)")
            return nil
        }
    }
    static func make() -> Renderer? {
        guard let (device, pipeline) = shared, let queue = device.makeCommandQueue() else { return nil }
        return Renderer(device: device, queue: queue, pipeline: pipeline)
    }
    private init(device: MTLDevice, queue: MTLCommandQueue, pipeline: MTLRenderPipelineState) {
        self.device = device
        self.queue = queue
        self.pipeline = pipeline
        super.init()
    }

    func aim(_ phase: Agent.Phase) {
        listening = phase == .listening
        // Blue all the time. Without color it looks as if it had stopped working, so what
        // it does shows in how it moves.
        switch phase {
        case .idle, .paused: (goal.warmth, goal.light, goal.sway, goalPace) = (1, 0.85, 0.1, 0.4)
        case .connecting: (goal.warmth, goal.light, goal.sway, goalPace) = (1, 0.95, 0.5, 1.8)
        case .thinking: (goal.warmth, goal.light, goal.sway, goalPace) = (1, 1.05, 0.6, 1.9)
        case .listening: (goal.warmth, goal.light, goal.sway, goalPace) = (1, 0.95, 0.2, 0.8)
        case .acting: (goal.warmth, goal.light, goal.sway, goalPace) = (1, 1.1, 1, 2.4)
        }
    }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}
    func draw(in view: MTKView) {
        let now = CACurrentMediaTime()
        let step = Float(min(now - last, 0.1))
        last = now
        goal.swell = listening ? Float(max(0, min(1, level()))) : 0
        let ease = 1 - exp(-step * 7)
        values.warmth += (goal.warmth - values.warmth) * ease
        values.light += (goal.light - values.light) * ease
        values.sway += (goal.sway - values.sway) * ease
        values.swell += (goal.swell - values.swell) * (1 - exp(-step * 16))
        pace += (goalPace - pace) * ease
        Self.clock = (Self.clock.time + Float(min(now - Self.clock.at, 0.1)) * pace, now)
        values.time = Self.clock.time
        if tug == nil { stretch = Stretch() }
        stretch.go(to: Stretch.reach(tug?.pull ?? .zero), held: tug?.held == true, for: step)
        (values.pullX, values.pullY) = (stretch.at.x, stretch.at.y)
        updateRate(view, at: now)
        Self.latest = values
        guard let pass = view.currentRenderPassDescriptor, let drawable = view.currentDrawable,
              let buffer = queue.makeCommandBuffer(),
              let encoder = buffer.makeRenderCommandEncoder(descriptor: pass)
        else { return }
        encoder.setRenderPipelineState(pipeline)
        var shown = values
        shown.sway += (Self.round - shown.sway) * calm
        encoder.setFragmentBytes(&shown, length: MemoryLayout<Values>.stride, index: 0)
        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        encoder.endEncoding()
        buffer.present(drawable)
        buffer.commit()
    }

    /// One still picture of the drop, for the icon. The drop is two thirds as wide
    /// as the picture, with the shadow around it.
    static func still(_ side: Int, time: Float = 2.2) -> CGImage? {
        guard let me = make() else { return nil }
        let form = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: side, height: side, mipmapped: false)
        form.usage = [.renderTarget, .shaderRead]
        form.storageMode = .shared
        guard let texture = me.device.makeTexture(descriptor: form), let buffer = me.queue.makeCommandBuffer() else { return nil }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = texture
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        pass.colorAttachments[0].storeAction = .store
        guard let encoder = buffer.makeRenderCommandEncoder(descriptor: pass) else { return nil }
        // At rest it is an even circle.
        var values = Values(time: time, warmth: 1, light: 1, swell: 0, sway: round)
        encoder.setRenderPipelineState(me.pipeline)
        encoder.setFragmentBytes(&values, length: MemoryLayout<Values>.stride, index: 0)
        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        encoder.endEncoding()
        buffer.commit()
        buffer.waitUntilCompleted()
        var bytes = [UInt8](repeating: 0, count: side * side * 4)
        texture.getBytes(&bytes, bytesPerRow: side * 4, from: MTLRegionMake2D(0, 0, side, side), mipmapLevel: 0)
        let info = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
        return bytes.withUnsafeMutableBytes {
            CGContext(data: $0.baseAddress, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: info)?.makeImage()
        }
    }

    private static let shader = """
    #include <metal_stdlib>
    using namespace metal;
    struct Values { float time, warmth, light, swell, sway, pullX, pullY; };
    struct Point { float4 position [[position]]; float2 uv; };
    vertex Point corners(uint i [[vertex_id]]) {
        float2 p = float2(i & 1, i >> 1);
        return { float4(p * 2 - 1, 0, 1), (float2(p.x, 1 - p.y) - 0.5) * 3.0 };
    }
    // The drop has a radius of 1. Its edge gives a little, like water.
    static float edge(float2 p, constant Values &v) {
        float a = atan2(p.y, p.x), t = v.time;
        float wobble = 0.030 * sin(2 * a + t * 1.3) + 0.022 * sin(3 * a - t * 1.9) + 0.012 * sin(5 * a + t * 2.6);
        float round = 1.0 + 0.10 * v.swell + wobble * (0.35 + v.sway + 0.9 * v.swell);
        float2 pull = float2(v.pullX, v.pullY);
        float far = length(pull);
        if (far < 0.001) return length(p) / round - 1.0;
        // A smaller drop is pulled out of the large one, and they melt into each other.
        // The large one gets thinner for it.
        float big = length(p + pull * 0.16) - round * (1.0 - 0.17 * min(far, 1.2));
        float small = length(p - pull * 0.74) - (0.66 - 0.14 * min(far, 1.2));
        float melt = 0.55, mix_ = saturate(0.5 + 0.5 * (big - small) / melt);
        float both = mix(big, small, mix_) - melt * mix_ * (1.0 - mix_) * saturate(far * 2.5);
        return mix(length(p) / round - 1.0, both, saturate(far * 4.0));
    }
    // The logo's wave: low on the left, high in the middle, then level.
    static float wave(float x, constant Values &v) {
        float t = v.time;
        float still = 0.34 * sin(3.3 * x + 0.35) * exp(-1.1 * x * x);
        float run = 0.30 * sin(4.4 * x - t * 3.2) * exp(-1.2 * x * x);
        float voice = 0.36 * v.swell * sin(4.8 * x - t * 6.0) * exp(-1.5 * x * x);
        return mix(still * 0.75 + 0.05 * sin(2 * x + t), run + 0.25 * still, saturate(v.sway)) + voice;
    }
    // How far a point really is from the wave, and in y where along it that is. A guess
    // from the slope alone draws streaks up and down where the wave is steep.
    static float2 nearest(float2 q, constant Values &v) {
        const int parts = 28;
        float2 best = float2(9, 0), from = float2(-1.05, -wave(-1.05, v));
        for (int i = 1; i <= parts; i++) {
            float x = -1.05 + 2.1 * float(i) / parts;
            float2 to = float2(x, -wave(x, v)), way = to - from;
            float2 at = from + way * saturate(dot(q - from, way) / dot(way, way));
            float far = distance(q, at);
            if (far < best.x) best = float2(far, at.x);
            from = to;
        }
        return best;
    }
    fragment float4 flow(Point in [[stage_in]], constant Values &v [[buffer(0)]]) {
        float2 p = in.uv;
        float t = v.time, d = edge(p, v), soft = fwidth(d) * 0.75 + 0.002;
        float inside = smoothstep(soft, -soft, d);
        // A shadow of its own, a little below.
        float under = edge(p - float2(0, 0.10), v);
        float shadow = 0.34 * exp(-max(under, 0.0) * 6.5) * (1 - inside) * smoothstep(0.46, 0.2, max(under, 0.0));
        if (inside <= 0) return float4(0, 0, 0, shadow);

        // Treat it as a dome. z is its height, n the way it faces.
        float r = saturate(1.0 + d);
        float z = sqrt(max(1.0 - r * r, 0.0));
        float2 way = p / max(length(p), 1e-4);
        float3 n = normalize(float3(way * r, z + 0.12));
        // What is inside looks bent, more so toward the rim.
        float2 q = (p - 0.22 * float2(v.pullX, v.pullY)) * (0.80 + 0.20 * z);

        float swirl = sin(2.6 * q.x + 1.7 * q.y - t * 1.1 + 1.3 * sin(2.1 * q.y + t * 0.9));
        float2 sun = 0.48 * float2(cos(t * 0.9), sin(t * 0.9 + 0.6));
        float pool = exp(-2.6 * dot(q - sun, q - sun));
        float2 back = -0.42 * float2(cos(t * 0.7 + 1.0), sin(t * 0.7));
        float dark = exp(-2.2 * dot(q - back, q - back));

        float3 deep = mix(float3(0.24, 0.26, 0.29), float3(0.02, 0.20, 0.82), v.warmth);
        float3 body = mix(float3(0.55, 0.58, 0.62), float3(0.07, 0.52, 1.00), v.warmth);
        float3 glow = mix(float3(0.86, 0.89, 0.93), float3(0.42, 0.93, 1.00), v.warmth);
        float height = saturate(0.5 - 0.42 * q.y);
        float3 color = mix(deep, body, saturate(0.30 + 0.62 * height + 0.16 * swirl));
        color = mix(color, glow, saturate(0.72 * pool + 0.12 * swirl + 0.18 * v.swell));
        color = mix(color, deep, 0.45 * dark);

        // The wave is light inside the glass, not a line on it. It only gets
        // clear when somebody talks.
        float2 near = nearest(q, v);
        float far = near.x, line = far * sign(q.y + wave(q.x, v));
        float ends = smoothstep(0.92, 0.25, abs(near.y));
        float soft_ = mix(0.17, 0.085, v.swell);
        float ink = exp(-(far * far) / (soft_ * soft_)) * ends * (0.30 + 0.62 * v.swell);
        // One side of a fold catches the light and the other loses it.
        float fold = clamp(line / 0.22, -1.0, 1.0) * exp(-far * 5.0) * ends * smoothstep(1.0, 0.6, length(q));
        color = mix(color, fold > 0 ? deep : glow, 0.26 * abs(fold));
        color = mix(color, mix(glow, float3(1), 0.55 + 0.4 * v.swell), ink);

        // The rim: bright where the light comes from, and where it leaves again.
        float fresnel = pow(1.0 - z, 2.4);
        float key = dot(way, normalize(float2(-0.45, -0.89)));
        float rim = smoothstep(0.17, 0.02, -d) * smoothstep(-0.005, 0.03, -d);
        float lit = rim * (0.20 + 0.80 * pow(max(key, 0.0), 1.6) + 0.62 * pow(max(-key, 0.0), 3.0));
        color = mix(color, glow, 0.55 * fresnel);
        color = mix(color, float3(1), saturate(lit));
        // One clear reflection near the top.
        float2 g = (p - float2(-0.26, -0.60)) * float2(1.0, 2.1);
        color = mix(color, float3(1), 0.42 * smoothstep(0.34, 0.05, length(g + float2(0, 0.10 * g.x))));

        color *= mix(0.72, 1.0, saturate(v.light));
        float clear = 0.80 + 0.16 * fresnel + 0.2 * ink + 0.2 * lit;
        float alpha = inside * saturate(clear) * saturate(0.55 + 0.5 * v.light);
        return float4(color * alpha, alpha + shadow * (1 - alpha));
    }
    """
}
