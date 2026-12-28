import AppKit
import SceneKit
import Testing
@testable import DuoPreview

/// Touches are found by geometry, separately from the shader that bends the picture, so check they agree.
@MainActor
@Test(arguments: [(0.0, 0.0, 0.0), (180, 0, 0), (115, 0, 0), (70, 0, 0), (120, 1, 0), (150, 0, 25), (0, 1, -20)])
func touchesLandWhereTheGlassIsDrawn(_ angle: Double, _ roll: Double, _ yaw: Double) throws {
    let assets = try Assets.locate()
    let device = try DeviceScene(.duo, file: assets.file(for: .duo))
    let view = SCNView(frame: CGRect(x: 0, y: 0, width: 1100, height: 800))
    view.scene = device.scene
    view.pointOfView = device.camera
    device.apply(.init(angle: angle, roll: roll, yaw: yaw, pitch: 0))
    device.frame(in: view.bounds.size, area: view.bounds.insetBy(dx: 40, dy: 40))
    let display: Display = angle < 40 ? .cover : .inner
    // The bent strip itself is approximated by two planes, so stay clear of the crease.
    let columns: [CGFloat] = [0.06, 0.3, 0.44, 0.56, 0.7, 0.94]
    for u in columns {
        for v in [0.1, 0.5, 0.9] as [CGFloat] {
            let point: SCNVector3
            if display == .inner, u < 0.5 {
                // The moving half of the inner glass, turned about the hinge by hand.
                let bend = (180 - angle) * .pi / 180, x = DeviceScene.innerGlass.minX + u * DeviceScene.innerGlass.width
                let dz = DeviceScene.innerZ - DeviceScene.hingeZ
                let turned = SCNVector3(cos(bend) * x + sin(bend) * dz, DeviceScene.innerGlass.maxY - v * DeviceScene.innerGlass.height,
                                        -sin(bend) * x + cos(bend) * dz + DeviceScene.hingeZ)
                point = device.bodySpace(turned)
            } else {
                point = device.corner(display, u: u, v: v)
            }
            let onScreen = view.projectPoint(point)
            let hit = device.hit(from: view.unprojectPoint(SCNVector3(onScreen.x, onScreen.y, 0)),
                                 to: view.unprojectPoint(SCNVector3(onScreen.x, onScreen.y, 1)))
            let found = try #require(hit, "nothing at u \(u) v \(v)")
            #expect(found.display == display)
            #expect(abs(found.u - u) < 0.004 && abs(found.v - v) < 0.004, "wanted \(u), \(v), found \(found.u), \(found.v)")
        }
    }
}
