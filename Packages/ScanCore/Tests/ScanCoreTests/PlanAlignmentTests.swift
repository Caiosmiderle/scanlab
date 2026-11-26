import XCTest
import simd
@testable import ScanCore

final class PlanAlignmentTests: XCTestCase {

    /// Cômodo de 4 m (em X) por 3 m (em Z) e 2,5 m de altura: quatro paredes, cada uma
    /// com dois triângulos e a normal apontando para dentro, girado pelo ângulo dado em
    /// torno do eixo vertical. Também tem um piso, que não deve influenciar o ângulo.
    private func room(rotatedBy degrees: Float, classifyWalls: Bool = true) -> WorldMesh {
        let w: Float = 4
        let d: Float = 3
        let h: Float = 2.5
        // Cada parede: quatro cantos, na ordem que dá a normal para dentro do cômodo.
        let walls: [[SIMD3<Float>]] = [
            [SIMD3(0, 0, 0), SIMD3(w, 0, 0), SIMD3(w, h, 0), SIMD3(0, h, 0)],
            [SIMD3(w, 0, 0), SIMD3(w, 0, d), SIMD3(w, h, d), SIMD3(w, h, 0)],
            [SIMD3(w, 0, d), SIMD3(0, 0, d), SIMD3(0, h, d), SIMD3(w, h, d)],
            [SIMD3(0, 0, d), SIMD3(0, 0, 0), SIMD3(0, h, 0), SIMD3(0, h, d)]
        ]
        let floor: [SIMD3<Float>] = [SIMD3(0, 0, 0), SIMD3(0, 0, d), SIMD3(w, 0, d), SIMD3(w, 0, 0)]
        // Gira o cômodo de modo que as paredes passem a ter a direção `degrees`.
        let turn = -degrees * Float.pi / 180

        var positions: [Float] = []
        var indices: [UInt32] = []
        var classifications: [UInt8] = []
        for (quadIndex, quad) in (walls + [floor]).enumerated() {
            let base = UInt32(positions.count / 3)
            for corner in quad {
                let rotated = PlanAlignment.rotate(corner, angle: turn)
                positions.append(contentsOf: [rotated.x, rotated.y, rotated.z])
            }
            indices.append(contentsOf: [base, base + 1, base + 2, base, base + 2, base + 3])
            let isFloor = quadIndex == 4
            let value: UInt8 = isFloor ? 2 : (classifyWalls ? 1 : 0)
            classifications.append(contentsOf: [value, value])
        }
        let mesh = WorldMesh(positions: positions,
                             normals: [Float](repeating: 0, count: positions.count),
                             indices: indices,
                             classifications: classifications)
        return mesh
    }

    private func degrees(_ radians: Float) -> Float {
        return radians * 180 / Float.pi
    }

    func testRotateMatchesTheDocumentedDirection() {
        // Um vetor a 30 graus girado por 30 graus fica sobre o eixo X.
        let t = 30 * Float.pi / 180
        let rotated = PlanAlignment.rotate(SIMD3<Float>(cos(t), 5, sin(t)), angle: t)
        XCTAssertEqual(rotated.x, 1, accuracy: 1e-5)
        XCTAssertEqual(rotated.y, 5)
        XCTAssertEqual(rotated.z, 0, accuracy: 1e-5)
        // Igual à rotação do simd.
        let viaQuaternion = simd_quatf(angle: t, axis: SIMD3<Float>(0, 1, 0)).act(SIMD3<Float>(cos(t), 5, sin(t)))
        XCTAssertEqual(rotated.x, viaQuaternion.x, accuracy: 1e-5)
        XCTAssertEqual(rotated.z, viaQuaternion.z, accuracy: 1e-5)
    }

    func testAlignedRoomGivesZero() {
        XCTAssertEqual(degrees(PlanAlignment.wallAngle(mesh: room(rotatedBy: 0))), 0, accuracy: 0.01)
    }

    func testRotatedRoomIsDetected() {
        XCTAssertEqual(degrees(PlanAlignment.wallAngle(mesh: room(rotatedBy: 30))), 30, accuracy: 0.01)
        XCTAssertEqual(degrees(PlanAlignment.wallAngle(mesh: room(rotatedBy: -20))), -20, accuracy: 0.01)
        // 60 graus é o mesmo que -30 para um cômodo de ângulos retos.
        XCTAssertEqual(degrees(PlanAlignment.wallAngle(mesh: room(rotatedBy: 60))), -30, accuracy: 0.01)
    }

    func testWorksWithoutClassification() {
        // Sem paredes classificadas, usa as faces verticais.
        XCTAssertEqual(degrees(PlanAlignment.wallAngle(mesh: room(rotatedBy: 25, classifyWalls: false))), 25, accuracy: 0.01)
    }

    func testAlignedBoundsMeasureTheWalls() throws {
        let mesh = room(rotatedBy: 30)

        // Sem alinhar, a caixa mede a diagonal e sai maior que o cômodo.
        let raw = try XCTUnwrap(PlanAlignment.alignedBounds(positions: mesh.positions, angle: 0))
        XCTAssertGreaterThan(raw.max.x - raw.min.x, 4.5)

        let angle = PlanAlignment.wallAngle(mesh: mesh)
        let aligned = try XCTUnwrap(PlanAlignment.alignedBounds(positions: mesh.positions, angle: angle))
        let extent = aligned.max - aligned.min
        XCTAssertEqual(extent.x, 4, accuracy: 1e-3)
        XCTAssertEqual(extent.z, 3, accuracy: 1e-3)
        XCTAssertEqual(extent.y, 2.5, accuracy: 1e-3)
    }

    func testNoVerticalFacesGivesZero() {
        let floorOnly = MeshBuilder.worldMesh(from: [TestMeshes.quadAnchor()])
        XCTAssertEqual(PlanAlignment.wallAngle(mesh: floorOnly), 0)
        XCTAssertEqual(PlanAlignment.angle(directions: [], weights: []), 0)
        XCTAssertNil(PlanAlignment.alignedBounds(positions: [], angle: 0))
    }

    func testCropUsesTheAlignedBox() {
        // Um quadrado no chão, de (0,0,0) a (1,0,1), girado 45 graus: os centros das duas
        // faces ficam em lados opostos da diagonal. Com o mesmo ângulo, a caixa alinhada
        // que cobre só a metade "de cima" pega uma face só.
        let anchor = TestMeshes.quadAnchor()
        let angle = 45 * Float.pi / 180
        // Centros das faces no mundo: (0,667; 0; 0,333) e (0,333; 0; 0,667).
        // Girados por 45 graus, a coordenada z vira -0,236 e +0,236.
        let result = MeshCropper.crop(anchors: [anchor],
                                      boxMin: SIMD3<Float>(-5, -1, 0),
                                      boxMax: SIMD3<Float>(5, 1, 5),
                                      removeInside: false,
                                      yAngle: angle)
        XCTAssertEqual(MeshCropper.faceCount(result), 1)
        XCTAssertEqual(result[0].indices.count, 3)

        // Sem ângulo, as duas faces estão com z positivo e ficam.
        let unrotated = MeshCropper.crop(anchors: [anchor],
                                         boxMin: SIMD3<Float>(-5, -1, 0),
                                         boxMax: SIMD3<Float>(5, 1, 5),
                                         removeInside: false)
        XCTAssertEqual(MeshCropper.faceCount(unrotated), 2)
    }
}
