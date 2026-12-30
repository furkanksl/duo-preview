import AppKit
import SceneKit

/// Apple's model of a phone. The iPhone Duo is rigged to fold; the iPhone 13 is one solid piece.
///
/// Units are centimetres with the hinge at the origin. The camera half stays put, the cover half
/// turns about the hinge axis, and the inner glass bends through a short strip between them.
/// Node names and measurements follow Doan Labs' MIT-licensed simulator (vendor/DUO-LICENSE.txt).
@MainActor
final class DeviceScene {
    static let hingeZ: CGFloat = 0.275454
    private static let hingeY: CGFloat = 5.8974
    static let innerZ: CGFloat = 0.24948
    /// Cover glass in its open position, facing away from the viewer.
    static let coverZ: CGFloat = 2 * hingeZ - 0.825538
    static let innerGlass = CGRect(x: -7.89935, y: 0.34562 - hingeY, width: 15.7987, height: 11.1035)
    static let coverGlass = CGRect(x: -7.97331, y: 0.27173 - hingeY, width: 7.73935, height: 11.2513)
    static let bodyHalfWidth: CGFloat = 8.29
    static let bodyHeight: CGFloat = 11.84
    static let eye: CGFloat = 46

    private enum Part {
        static let moving = "upTUAKvMVkPOMKq"
        static let innerScreen = "UXtsBZYlaUvHoEh"
        static let coverScreen = "hhgAIoCGsHXeDPY"
        /// Glass, bezel and hinge skin that span both halves.
        static let flexible: Set = ["JnJdTkxbQgUtLwU", "xdyyaajWsatVNxN", "UXtsBZYlaUvHoEh", "MvKPXGSdYDVvSpk"]
        static let spine = "MvKPXGSdYDVvSpk"
        /// An invisible proxy as large as the whole phone.
        static let phantom = "lJPfQMFXvvcmdtA"
        static let phantom13 = "jaPSbrJHwvorebv"
        static let screen13 = "ioDBzfzIIunfwUe"
    }

    /// Space the iPhone 13 takes up, facing the viewer. The cameras stand out at the back.
    private static let body13 = (halfWidth: 3.62 as CGFloat, height: 14.6 as CGFloat, back: -0.572 as CGFloat, front: 0.465 as CGFloat)
    private static let screenWidth13: CGFloat = 6.452
    /// The iPhone 13's display, measured from its mesh.
    private var mainGlass = CGRect.zero
    private var mainZ: CGFloat = 0

    struct Pose: Equatable {
        /// 0 is closed, 180 is flat open.
        var angle: CGFloat = 0
        /// Clockwise quarter turn, 0...1, animatable.
        var roll: CGFloat = 0
        var yaw: CGFloat = 0
        var pitch: CGFloat = 0
    }

    let scene = SCNScene()
    let camera = SCNNode()
    /// A second camera for recordings, with a backdrop only it can see.
    let film = SCNNode()
    private let backdrop = SCNNode(geometry: SCNPlane(width: 1, height: 1))
    private static let backdropMask = 2
    private let orbit = SCNNode()
    private let roll = SCNNode()
    private let lean = SCNNode()
    private let body = SCNNode()
    private let hinge = SCNNode()
    private var flexibleMaterials: [SCNMaterial] = []
    private let screens: [Display: SCNMaterial]
    let model: Model
    private(set) var pose = Pose()
    /// Edge of each display, from the mesh itself, in 0...1 from its top left.
    private(set) var outlines: [Display: [CGPoint]] = [:]

    init(_ model: Model, file url: URL) throws {
        self.model = model
        screens = Dictionary(uniqueKeysWithValues: (model.folds ? [.cover, .inner] : [Display.main]).map { ($0, SCNMaterial()) })
        let source: SCNScene
        do {
            source = try SCNScene(url: url)
        } catch {
            throw PreviewError("The \(model.title) model is missing. Run python3 scripts/prepare-model.py and rebuild.")
        }
        scene.rootNode.addChildNode(orbit)
        orbit.addChildNode(roll)
        roll.addChildNode(lean)
        lean.addChildNode(body)
        body.addChildNode(hinge)
        hinge.position = SCNVector3(0, 0, Self.hingeZ)

        for material in screens.values {
            material.lightingModel = .constant
            material.diffuse.contents = NSColor.black
            material.diffuse.wrapS = .clamp
            material.diffuse.wrapT = .clamp
            material.diffuse.maxAnisotropy = 8
            material.shaderModifiers = [.surface: Self.screenShader]
            material.setValue(NSNumber(value: Float(0)), forKey: "glow")
            material.setValue(NSNumber(value: Float(0)), forKey: "fold")
        }
        if model.folds { try mount(source) } else { try mountSolid(source) }
        light()

        let lens = SCNCamera()
        lens.projectionDirection = .vertical
        lens.zNear = 5
        lens.zFar = 120
        camera.camera = lens
        camera.position = SCNVector3(0, 0, Self.eye)
        lens.categoryBitMask = ~Self.backdropMask
        scene.rootNode.addChildNode(camera)
        apply(Pose())
    }

    // MARK: Building

    private func mountSolid(_ source: SCNScene) throws {
        guard let screen = source.rootNode.childNode(withName: Part.screen13, recursively: true), screen.geometry != nil else {
            throw PreviewError("The \(model.title) model has no display.")
        }
        func bounds(_ node: SCNNode, _ matrix: SCNMatrix4) -> (SCNVector3, SCNVector3) {
            let holder = SCNNode(), copy = SCNNode(geometry: node.geometry)
            copy.transform = matrix
            holder.addChildNode(copy)
            return holder.boundingBox
        }
        let raw = bounds(screen, screen.worldTransform)
        let scale = Self.screenWidth13 / (raw.1.x - raw.0.x)
        // Apple's faces away.
        let toBody = SCNMatrix4Mult(SCNMatrix4Translate(SCNMatrix4MakeScale(scale, scale, scale), 0, 0.02, 0), SCNMatrix4MakeRotation(.pi, 0, 1, 0))
        let (low, high) = bounds(screen, SCNMatrix4Mult(screen.worldTransform, toBody))
        mainGlass = CGRect(x: low.x, y: low.y, width: high.x - low.x, height: high.y - low.y)
        mainZ = high.z
        source.rootNode.enumerateHierarchy { node, _ in
            guard let geometry = node.geometry, node.name != Part.phantom13 else { return }
            let matrix = SCNMatrix4Mult(node.worldTransform, toBody)
            guard node === screen else {
                let copy = SCNNode(geometry: geometry)
                copy.transform = matrix
                return body.addChildNode(copy)
            }
            let glass = Self.bake(geometry, matrix, flat: 1, glass: mainGlass)
            if let uv = glass.sources(for: .texcoord).first { outlines[.main] = Self.notched(uv) }
            glass.materials = [screens[.main]!]
            body.addChildNode(SCNNode(geometry: glass))
        }
    }

    private func mount(_ source: SCNScene) throws {
        // Bake every mesh into body space, so the fold only ever deals with one coordinate system.
        var found = 0
        var meshes: [(SCNNode, SCNMatrix4, Bool)] = []
        var span: CGFloat = 0
        source.rootNode.enumerateHierarchy { node, _ in
            guard node.geometry != nil, node.name != Part.phantom else { return }
            var ancestor: SCNNode? = node
            while let current = ancestor, current.name != Part.moving { ancestor = current.parent }
            meshes.append((node, node.worldTransform, ancestor != nil))
            if node.name == Part.innerScreen {
                let (low, high) = node.boundingBox
                let a = node.convertPosition(low, to: nil), b = node.convertPosition(high, to: nil)
                span = abs(b.x - a.x)
            }
        }
        guard span > 0 else { throw PreviewError("The iPhone Duo model has no inner display.") }
        // SceneKit may or may not have applied the file's metres-per-unit, so measure instead.
        let scale = Self.innerGlass.width / span
        let toBody = SCNMatrix4Translate(SCNMatrix4MakeScale(scale, scale, scale), 0, -Self.hingeY, 0)

        for (node, world, moving) in meshes {
            let matrix = SCNMatrix4Mult(world, toBody)
            let name = node.name ?? ""
            let flexible = Part.flexible.contains(name)
            let copy: SCNNode
            if flexible || name == Part.coverScreen {
                copy = SCNNode(geometry: Self.bake(node.geometry!, matrix, flat: name == Part.innerScreen ? 1 : name == Part.coverScreen ? -1 : 0,
                                                    glass: name == Part.innerScreen ? Self.innerGlass : Self.coverGlass))
                copy.geometry?.materials = node.geometry!.materials
            } else {
                copy = SCNNode(geometry: node.geometry)
                copy.transform = matrix
            }
            if name == Part.innerScreen || name == Part.coverScreen {
                found += 1
                let display: Display = name == Part.innerScreen ? .inner : .cover
                if let uv = copy.geometry?.sources(for: .texcoord).first { outlines[display] = Self.hull(uv) }
                copy.geometry?.materials = [screens[display]!]
            }
            if name == Part.spine {
                // Apple's opacity map hides the spine once the phone bends, leaving a gap you can see through.
                let metal = SCNMaterial()
                metal.lightingModel = .physicallyBased
                metal.diffuse.contents = NSColor(red: 0.62, green: 0.6, blue: 0.57, alpha: 1)
                metal.metalness.contents = 1.0
                metal.roughness.contents = 0.38
                metal.isDoubleSided = true
                copy.geometry?.materials = [metal]
            }
            if flexible {
                for material in copy.geometry!.materials {
                    var modifiers = material.shaderModifiers ?? [:]
                    modifiers[.geometry] = Self.bendShader
                    material.shaderModifiers = modifiers
                    material.setValue(NSNumber(value: Float(0)), forKey: "foldAngle")
                    flexibleMaterials.append(material)
                }
                // The shader moves these vertices, so SceneKit's own bounds would cull them.
                copy.geometry?.boundingBox = (SCNVector3(-9, -7, -9), SCNVector3(9, 7, 9))
                body.addChildNode(copy)
            } else if moving {
                copy.transform = SCNMatrix4Mult(copy.transform, SCNMatrix4MakeTranslation(0, 0, -Self.hingeZ))
                hinge.addChildNode(copy)
            } else {
                body.addChildNode(copy)
            }
        }
        guard found == 2 else { throw PreviewError("The iPhone Duo model is missing a display.") }
    }

    /// Transforms a mesh's vertices. `flat` marks a display and which way it faces; displays get their own
    /// texture coordinates, covering the glass from its top left.
    private static func bake(_ geometry: SCNGeometry, _ matrix: SCNMatrix4, flat: CGFloat, glass: CGRect) -> SCNGeometry {
        func read(_ source: SCNGeometrySource) -> [SIMD3<Double>] {
            source.data.withUnsafeBytes { bytes in
                (0..<source.vectorCount).map { index in
                    let start = source.dataOffset + index * source.dataStride
                    func component(_ i: Int) -> Double {
                        let at = start + i * source.bytesPerComponent
                        return source.bytesPerComponent == 8
                            ? bytes.loadUnaligned(fromByteOffset: at, as: Double.self)
                            : Double(bytes.loadUnaligned(fromByteOffset: at, as: Float.self))
                    }
                    return SIMD3(component(0), component(1), component(2))
                }
            }
        }
        let m = matrix
        func point(_ p: SIMD3<Double>, _ w: Double) -> SCNVector3 {
            SCNVector3(p.x * m.m11 + p.y * m.m21 + p.z * m.m31 + w * m.m41,
                       p.x * m.m12 + p.y * m.m22 + p.z * m.m32 + w * m.m42,
                       p.x * m.m13 + p.y * m.m23 + p.z * m.m33 + w * m.m43)
        }
        guard let positions = geometry.sources(for: .vertex).first else { return geometry }
        let vertices = read(positions).map { point($0, 1) }
        var sources = [SCNGeometrySource(vertices: vertices)]
        if flat != 0 {
            // Apple rounds the normals at the rim, which would band the picture on the glass.
            sources.append(SCNGeometrySource(normals: vertices.map { _ in SCNVector3(0, 0, flat) }))
        } else if let normals = geometry.sources(for: .normal).first {
            sources.append(SCNGeometrySource(normals: read(normals).map {
                let n = point($0, 0)
                let length = max(1e-9, sqrt(n.x * n.x + n.y * n.y + n.z * n.z))
                return SCNVector3(n.x / length, n.y / length, n.z / length)
            }))
        }
        if flat != 0 {
            sources.append(SCNGeometrySource(textureCoordinates: vertices.map {
                let u = ($0.x - glass.minX) / glass.width
                return CGPoint(x: flat > 0 ? u : 1 - u, y: 1 - ($0.y - glass.minY) / glass.height)
            }))
        } else {
            sources += geometry.sources(for: .texcoord)
        }
        return SCNGeometry(sources: sources, elements: geometry.elements)
    }

    private static func points(_ source: SCNGeometrySource) -> [CGPoint] {
        source.data.withUnsafeBytes { bytes in
            (0..<source.vectorCount).map { index in
                let at = source.dataOffset + index * source.dataStride, size = source.bytesPerComponent
                func read(_ offset: Int) -> CGFloat {
                    size == 8 ? bytes.loadUnaligned(fromByteOffset: offset, as: Double.self)
                        : CGFloat(bytes.loadUnaligned(fromByteOffset: offset, as: Float.self))
                }
                return CGPoint(x: read(at), y: read(at + size))
            }
        }.sorted { ($0.x, $0.y) < ($1.x, $1.y) }
    }

    /// The rounded outline with the notch cut out of its top edge.
    private static func notched(_ source: SCNGeometrySource) -> [CGPoint] {
        func inNotch(_ p: CGPoint) -> Bool { p.y < 0.045 && abs(p.x - 0.5) < 0.23 }
        // The hull runs along the top from left to right, as the notch's own points do once sorted.
        let edge = hull(source).filter { !inNotch($0) }
        let split = edge.firstIndex { $0.x > 0.5 } ?? edge.endIndex
        return edge[..<split] + points(source).filter(inNotch) + edge[split...]
    }

    /// Convex hull of a display's texture coordinates, which is exactly its rounded outline.
    private static func hull(_ source: SCNGeometrySource) -> [CGPoint] {
        let points = points(source)
        func half(_ points: [CGPoint]) -> [CGPoint] {
            var chain: [CGPoint] = []
            for p in points {
                while chain.count > 1, case let (a, b) = (chain[chain.count - 2], chain[chain.count - 1]),
                      (b.x - a.x) * (p.y - a.y) - (b.y - a.y) * (p.x - a.x) <= 0 { chain.removeLast() }
                chain.append(p)
            }
            return Array(chain.dropLast())
        }
        return half(points) + half(points.reversed())
    }

    private static let bendShader = """
    #pragma arguments
    float foldAngle;
    #pragma body
    {
        const float hz = 0.275454;
        const float w = 0.35;
        float c = cos(foldAngle), s = sin(foldAngle);
        float3 p = _geometry.position.xyz;
        float2 tangent = float2(1.0, 0.0);
        if (p.x <= -w) {
            p.xz = float2(c * p.x + s * (p.z - hz), -s * p.x + c * (p.z - hz) + hz);
            tangent = float2(c, -s);
        } else if (p.x < w) {
            // Hermite strip joining the two halves without a crease.
            float t = (p.x + w) / (2.0 * w), t2 = t * t, t3 = t2 * t;
            float2 a = float2(-c * w + s * (p.z - hz), s * w + c * (p.z - hz) + hz);
            float2 b = float2(w, p.z);
            float2 ta = 2.0 * w * float2(c, -s), tb = float2(2.0 * w, 0.0);
            p.xz = (2.0*t3 - 3.0*t2 + 1.0) * a + (t3 - 2.0*t2 + t) * ta + (3.0*t2 - 2.0*t3) * b + (t3 - t2) * tb;
            tangent = normalize((6.0*t2 - 6.0*t) * a + (3.0*t2 - 4.0*t + 1.0) * ta
                              + (6.0*t - 6.0*t2) * b + (3.0*t2 - 2.0*t) * tb);
        }
        _geometry.position.xyz = p;
        float3 n = _geometry.normal;
        _geometry.normal = float3(tangent.x * n.x - tangent.y * n.z, n.y, tangent.y * n.x + tangent.x * n.z);
    }
    """

    /// Brightness, plus the soft shade a bent panel picks up next to its hinge.
    private static let screenShader = """
    #pragma arguments
    float glow;
    float fold;
    #pragma body
    {
        float distance = abs(_surface.diffuseTexcoord.x - 0.5);
        float crease = fold * 0.22 * exp(-distance * distance * 90.0);
        float facing = saturate(dot(normalize(_surface.normal), normalize(_surface.view)));
        float falloff = mix(1.0, 0.72 + 0.28 * facing, step(0.001, fold));
        _surface.diffuse.rgb *= glow * falloff * (1.0 - crease);
    }
    """

    private func light() {
        scene.lightingEnvironment.contents = Self.studio()
        // The iPhone 13's pale back would burn out under the light that suits the Duo's metal.
        scene.lightingEnvironment.intensity = model.folds ? 1.7 : 1.05
        let key = SCNLight()
        key.type = .directional
        key.intensity = model.folds ? 520 : 260
        let node = SCNNode()
        node.light = key
        node.position = SCNVector3(-14, 22, 30)
        node.look(at: SCNVector3Zero)
        scene.rootNode.addChildNode(node)
    }

    /// Softboxes in a grey room: long highlights for the titanium rim, dark gaps to give it shape.
    private static func studio() -> CGImage? {
        let width = 512, height = 256
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        let ramp = CGGradient(colorsSpace: nil, colors: [
            CGColor(gray: 0.20, alpha: 1), CGColor(gray: 0.42, alpha: 1), CGColor(gray: 0.72, alpha: 1),
        ] as CFArray, locations: [0, 0.5, 1])!
        context.drawLinearGradient(ramp, start: .zero, end: CGPoint(x: 0, y: height), options: [])
        func panel(_ rect: CGRect, _ gray: CGFloat, blur: CGFloat = 14) {
            context.setShadow(offset: .zero, blur: blur, color: CGColor(gray: gray, alpha: 1))
            context.setFillColor(CGColor(gray: gray, alpha: 1))
            context.fill(rect)
        }
        panel(CGRect(x: 20, y: 96, width: 60, height: 120), 1)
        panel(CGRect(x: 430, y: 110, width: 50, height: 110), 1)
        panel(CGRect(x: 180, y: 190, width: 150, height: 40), 1)
        panel(CGRect(x: 120, y: 60, width: 26, height: 150), 0.12, blur: 8)
        panel(CGRect(x: 366, y: 50, width: 26, height: 150), 0.12, blur: 8)
        return context.makeImage()
    }

    // MARK: Posing

    /// 0 when flat open, pi when closed.
    private var bend: CGFloat { model.folds ? (180 - pose.angle) * .pi / 180 : 0 }

    func apply(_ next: Pose) {
        pose = next
        SCNTransaction.begin()
        SCNTransaction.disableActions = true
        hinge.eulerAngles.y = bend
        for material in flexibleMaterials { material.setValue(NSNumber(value: Float(bend)), forKey: "foldAngle") }
        screens[.inner]?.setValue(NSNumber(value: Float(sin(min(bend, .pi / 2)))), forKey: "fold")
        // Share the bend between both halves, like holding a book, and settle square at either end.
        lean.eulerAngles.y = -0.5 * sin(bend)
        roll.eulerAngles.z = -.pi / 2 * next.roll
        body.position = SCNVector3(-centre, 0, 0)
        orbit.eulerAngles = SCNVector3(next.pitch * .pi / 180, next.yaw * .pi / 180, 0)
        SCNTransaction.commit()
    }

    /// Closed, the phone only fills the camera half's side of the hinge.
    private var centre: CGFloat { !model.folds ? 0 : (Self.bodyHalfWidth + min(0, -Self.bodyHalfWidth * cos(bend))) / 2 }

    /// Face-on with nothing bent: the one case where a flat view can stand in for the glass.
    var isFlat: Bool {
        (!model.folds || pose.angle == 0 || pose.angle == 180) && pose.yaw == 0 && pose.pitch == 0 && (pose.roll == 0 || pose.roll == 1)
    }

    /// Keeps the phone inside `area` of a view (origin bottom left), allowing for how perspective enlarges a raised half.
    /// Puts up the recording camera with a picture behind the phone, or takes it down.
    func filmCamera(_ picture: CGImage?) {
        SCNTransaction.begin()
        SCNTransaction.disableActions = true
        defer { SCNTransaction.commit() }
        guard let picture, let lens = camera.camera?.copy() as? SCNCamera else {
            film.removeFromParentNode()
            backdrop.geometry?.firstMaterial?.diffuse.contents = nil
            return
        }
        lens.categoryBitMask = -1
        film.camera = lens
        let material = backdrop.geometry!.firstMaterial!
        material.lightingModel = .constant
        material.diffuse.contents = picture
        // Drawn first and never in the way, so its distance doesn't matter.
        material.writesToDepthBuffer = false
        material.readsFromDepthBuffer = false
        backdrop.renderingOrder = -1000
        backdrop.categoryBitMask = Self.backdropMask
        backdrop.position = SCNVector3(0, 0, -Self.eye)
        backdrop.castsShadow = false
        film.addChildNode(backdrop)
        scene.rootNode.addChildNode(film)
    }

    func frame(in view: CGSize, area: CGRect, through other: SCNNode? = nil) {
        let camera = other ?? self.camera
        guard view.width > 0, view.height > 0, area.width > 40, area.height > 40 else { return }
        var low = CGPoint(x: CGFloat.infinity, y: .infinity), high = CGPoint(x: -CGFloat.infinity, y: -.infinity)
        let half = model.folds ? Self.bodyHalfWidth : Self.body13.halfWidth
        let tall = model.folds ? Self.bodyHeight : Self.body13.height
        for x in [-half, 0, half] {
            for y in [-tall / 2, tall / 2] {
                for z in model.folds ? [-0.55, 0.28] : [Self.body13.back, Self.body13.front] {
                    let local = x < 0 && model.folds ? turn(x, z) : (x, z)
                    let p = body.convertPosition(SCNVector3(local.0, y, local.1), to: nil)
                    let depth = Self.eye / max(1, Self.eye - p.z)
                    low = CGPoint(x: min(low.x, p.x * depth), y: min(low.y, p.y * depth))
                    high = CGPoint(x: max(high.x, p.x * depth), y: max(high.y, p.y * depth))
                }
            }
        }
        // Fit what is there, but don't let the closed phone balloon past the size it has when open.
        let t = pose.roll
        let openWidth = half * 2 * (1 - t) + tall * t
        let openHeight = tall * (1 - t) + half * 2 * t
        let fit = min(area.width / (high.x - low.x), area.height / (high.y - low.y))
        let scale = min(fit, 1.3 * min(area.width / openWidth, area.height / openHeight))
        SCNTransaction.begin()
        SCNTransaction.disableActions = true
        camera.camera?.fieldOfView = 2 * atan(view.height / 2 / scale / Self.eye) * 180 / .pi
        if other != nil { backdrop.scale = SCNVector3(view.width / scale, view.height / scale, 1) }
        camera.position = SCNVector3((view.width / 2 - area.midX) / scale + (low.x + high.x) / 2,
                                     (view.height / 2 - area.midY) / scale + (low.y + high.y) / 2, Self.eye)
        SCNTransaction.commit()
    }

    // While a window is being resized, SCNView's own projectPoint and unprojectPoint answer in the pixels of a
    // buffer that still has the old size. The camera always faces straight ahead, so work it out from there.

    /// Where a point in the scene appears in a view of this size.
    func project(_ point: SCNVector3, in view: CGSize) -> CGPoint {
        let scale = focal(view) / (camera.position.z - point.z)
        return CGPoint(x: view.width / 2 + (point.x - camera.position.x) * scale, y: view.height / 2 + (point.y - camera.position.y) * scale)
    }

    /// The nearest and farthest things that could be seen at a point in a view of this size.
    func ray(through point: CGPoint, in view: CGSize) -> (near: SCNVector3, far: SCNVector3) {
        let eye = camera.position, focal = focal(view), lens = camera.camera
        func at(_ depth: CGFloat) -> SCNVector3 {
            SCNVector3(eye.x + (point.x - view.width / 2) * depth / focal, eye.y + (point.y - view.height / 2) * depth / focal, eye.z - depth)
        }
        return (at(lens?.zNear ?? 1), at(lens?.zFar ?? 100))
    }

    private func focal(_ view: CGSize) -> CGFloat { view.height / 2 / tan((camera.camera?.fieldOfView ?? 60) * .pi / 360) }

    private func turn(_ x: CGFloat, _ z: CGFloat) -> (CGFloat, CGFloat) {
        let c = cos(bend), s = sin(bend), dz = z - Self.hingeZ
        return (c * x + s * dz, -s * x + c * dz + Self.hingeZ)
    }

    // MARK: Displays

    func show(_ texture: Any, on display: Display) {
        screens[display]?.diffuse.contents = texture
    }

    func setGlow(_ value: CGFloat, on display: Display) {
        screens[display]?.setValue(NSNumber(value: Float(value)), forKey: "glow")
    }

    /// Corner of a display in world space. `u` and `v` run 0...1 from its top left as you read it upright.
    func corner(_ display: Display, u: CGFloat, v: CGFloat) -> SCNVector3 {
        switch display {
        case .main:
            return body.convertPosition(SCNVector3(mainGlass.minX + u * mainGlass.width, mainGlass.maxY - v * mainGlass.height, mainZ), to: nil)
        case .inner:
            let glass = Self.innerGlass
            return body.convertPosition(SCNVector3(glass.minX + u * glass.width, glass.maxY - v * glass.height, Self.innerZ), to: nil)
        case .cover:
            let glass = Self.coverGlass
            return hinge.convertPosition(SCNVector3(glass.maxX - u * glass.width, glass.maxY - v * glass.height,
                                                    Self.coverZ - Self.hingeZ), to: nil)
        }
    }

    func bodySpace(_ point: SCNVector3) -> SCNVector3 { body.convertPosition(point, to: nil) }

    /// Finds the display under a ray. SceneKit's own hit test ignores the bend, which happens on the GPU.
    func hit(from near: SCNVector3, to far: SCNVector3) -> (display: Display, u: CGFloat, v: CGFloat)? {
        var best: (depth: CGFloat, display: Display, u: CGFloat, v: CGFloat)?
        func test(_ node: SCNNode, _ z: CGFloat, _ glass: CGRect, _ xs: ClosedRange<CGFloat>, front: CGFloat, _ display: Display) {
            let a = node.convertPosition(near, from: nil), b = node.convertPosition(far, from: nil)
            let dz = b.z - a.z
            guard dz * front < 0 else { return }
            let t = (z - a.z) / dz
            let x = a.x + t * (b.x - a.x), y = a.y + t * (b.y - a.y)
            guard t > 0, t < best?.depth ?? 1, xs.contains(x), (glass.minY...glass.maxY).contains(y) else { return }
            let u = (x - glass.minX) / glass.width
            best = (t, display, display == .cover ? 1 - u : u, (glass.maxY - y) / glass.height)
        }
        guard model.folds else {
            test(body, mainZ, mainGlass, mainGlass.minX...mainGlass.maxX, front: 1, .main)
            return best.map { ($0.display, $0.u, $0.v) }
        }
        let inner = Self.innerGlass, cover = Self.coverGlass
        test(body, Self.innerZ, inner, 0...inner.maxX, front: 1, .inner)
        test(hinge, Self.innerZ - Self.hingeZ, inner, inner.minX...0, front: 1, .inner)
        test(hinge, Self.coverZ - Self.hingeZ, cover, cover.minX...cover.maxX, front: -1, .cover)
        return best.map { ($0.display, $0.u, $0.v) }
    }
}
