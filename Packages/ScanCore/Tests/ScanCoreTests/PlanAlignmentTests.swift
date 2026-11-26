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

final class AlignedExportTests: XCTestCase {

    func testMeshRotationTurnsPositionsAndNormals() {
        var mesh = MeshBuilder.worldMesh(from: [TestMeshes.triangleAnchor()])
        let quarter = Float.pi / 2
        mesh.rotateAboutVertical(angle: quarter)
        // (1, 0, 0) a 0 grau passa a apontar para -90 graus: (0, 0, -1).
        XCTAssertEqual(mesh.positions[3], 0, accuracy: 1e-5)
        XCTAssertEqual(mesh.positions[5], -1, accuracy: 1e-5)
        // A normal +Z (90 graus) passa a 0 grau: +X.
        XCTAssertEqual(mesh.normals[0], 1, accuracy: 1e-5)
        XCTAssertEqual(mesh.normals[2], 0, accuracy: 1e-5)
        // A altura não muda.
        XCTAssertEqual(mesh.positions[7], 1)
    }

    func testZeroAngleChangesNothing() {
        let original = MeshBuilder.worldMesh(from: [TestMeshes.quadAnchor()])
        var mesh = original
        mesh.rotateAboutVertical(angle: 0)
        XCTAssertEqual(mesh.positions, original.positions)
    }

    func testTexturedMeshRotationKeepsUVs() {
        var mesh = TexturedMesh(positions: [1, 2, 0], normals: [1, 0, 0], uvs: [0.3, 0.7], indices: [])
        mesh.rotateAboutVertical(angle: Float.pi)
        XCTAssertEqual(mesh.positions[0], -1, accuracy: 1e-5)
        XCTAssertEqual(mesh.positions[1], 2)
        XCTAssertEqual(mesh.normals[0], -1, accuracy: 1e-5)
        XCTAssertEqual(mesh.uvs, [0.3, 0.7])
    }

    func testPlanAngleAndRotation() throws {
        // Cômodo 4 x 3 com as paredes giradas 20 graus.
        let turn = -20 * Float.pi / 180
        let corners = [SIMD2<Float>(0, 0), SIMD2<Float>(4, 0), SIMD2<Float>(4, 3), SIMD2<Float>(0, 3)].map {
            PlanAlignment.rotate($0, angle: turn)
        }
        var walls: [PlanSegment] = []
        for index in 0..<4 {
            walls.append(PlanSegment(start: corners[index], end: corners[(index + 1) % 4]))
        }
        let room = PlanRoom(name: "Sala", walls: walls,
                            openings: [PlanOpening(kind: .door, segment: walls[0])],
                            floorPolygon: corners)

        let angle = PlanAlignment.wallAngle(rooms: [room])
        XCTAssertEqual(angle * 180 / Float.pi, 20, accuracy: 0.01)

        let aligned = room.rotated(angle: angle)
        // Depois de alinhar, a primeira parede fica paralela a X, com 4 m.
        XCTAssertEqual(aligned.walls[0].start.y, aligned.walls[0].end.y, accuracy: 1e-4)
        XCTAssertEqual(abs(aligned.walls[0].end.x - aligned.walls[0].start.x), 4, accuracy: 1e-4)
        // Área e perímetro não mudam com o giro.
        XCTAssertEqual(try XCTUnwrap(aligned.area), 12, accuracy: 1e-3)
        XCTAssertEqual(aligned.perimeter, 14, accuracy: 1e-3)
        XCTAssertEqual(aligned.openings[0].segment, aligned.walls[0])
    }
}
