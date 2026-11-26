import Foundation
import simd

/// Alinhamento às paredes.
///
/// O sistema de coordenadas do ARKit nasce apontado para onde o aparelho estava no
/// começo do scan, então as paredes quase nunca ficam paralelas aos eixos X e Z. Visto de
/// cima o cômodo aparece girado, e qualquer caixa alinhada aos eixos (como a de dimensões)
/// mede a diagonal em vez das paredes.
///
/// Aqui se acha o ângulo das paredes e se gira o modelo em torno do eixo vertical (Y)
/// para elas ficarem paralelas a X e Z. Como os cômodos quase sempre têm paredes em
/// ângulo reto entre si, todas as direções de parede são "dobradas" num quarto de volta:
/// o ângulo de cada parede é multiplicado por 4, as direções são somadas como vetores e o
/// resultado é dividido por 4. Assim paredes a 0, 90, 180 e 270 graus votam juntas.
public enum PlanAlignment {

    /// Gira um ponto em torno do eixo Y pelo ângulo dado (radianos).
    ///
    /// É a mesma rotação de `simd_quatf(angle: angle, axis: (0, 1, 0))`: um vetor no plano
    /// horizontal com direção `atan2(z, x) = t` passa a ter direção `t - angle`.
    public static func rotate(_ point: SIMD3<Float>, angle: Float) -> SIMD3<Float> {
        let c = cos(angle)
        let s = sin(angle)
        return SIMD3<Float>(point.x * c + point.z * s, point.y, -point.x * s + point.z * c)
    }

    /// Ângulo que alinha as direções horizontais dadas aos eixos, em radianos, entre
    /// -45 e 45 graus. Devolve 0 se não houver direção dominante.
    /// - Parameter directions: direções no plano do piso como (x, z). Não precisam ser unitárias.
    /// - Parameter weights: peso de cada direção (por exemplo a área da face).
    public static func angle(directions: [SIMD2<Float>], weights: [Float]) -> Float {
        var sumCos: Double = 0
        var sumSin: Double = 0
        var total: Double = 0
        for index in 0..<min(directions.count, weights.count) {
            let direction = directions[index]
            let weight = Double(weights[index])
            if !(weight > 0) || !(direction.x.isFinite && direction.y.isFinite) {
                continue
            }
            if simd_length_squared(direction) < 1e-12 {
                continue
            }
            let theta = Double(atan2(direction.y, direction.x))
            sumCos += weight * cos(4 * theta)
            sumSin += weight * sin(4 * theta)
            total += weight
        }
        if total <= 0 {
            return 0
        }
        // Votos que se cancelam (paredes em todas as direções): não há direção dominante.
        let strength = (sumCos * sumCos + sumSin * sumSin).squareRoot() / total
        if strength < 0.05 {
            return 0
        }
        return Float(atan2(sumSin, sumCos) / 4)
    }

    /// Ângulo das paredes de uma malha (no mundo do ARKit, Y para cima).
    ///
    /// Usa as faces classificadas como parede pelo ARKit; se forem poucas, usa todas as
    /// faces quase verticais. Cada face vota com a sua área.
    public static func wallAngle(mesh: WorldMesh) -> Float {
        var wallDirections: [SIMD2<Float>] = []
        var wallWeights: [Float] = []
        var verticalDirections: [SIMD2<Float>] = []
        var verticalWeights: [Float] = []

        for face in 0..<mesh.faceCount {
            let ia = Int(mesh.indices[face * 3]) * 3
            let ib = Int(mesh.indices[face * 3 + 1]) * 3
            let ic = Int(mesh.indices[face * 3 + 2]) * 3
            let a = SIMD3<Float>(mesh.positions[ia], mesh.positions[ia + 1], mesh.positions[ia + 2])
            let b = SIMD3<Float>(mesh.positions[ib], mesh.positions[ib + 1], mesh.positions[ib + 2])
            let c = SIMD3<Float>(mesh.positions[ic], mesh.positions[ic + 1], mesh.positions[ic + 2])
            let cross = simd_cross(b - a, c - a)
            let doubleArea = simd_length(cross)
            if !(doubleArea.isFinite && doubleArea > 1e-9) {
                continue
            }
            let normal = cross / doubleArea
            // Só faces quase verticais dizem algo sobre a direção das paredes.
            if abs(normal.y) > 0.35 {
                continue
            }
            let direction = SIMD2<Float>(normal.x, normal.z)
            let weight = doubleArea / 2
            verticalDirections.append(direction)
            verticalWeights.append(weight)
            // Classificação do ARKit: 1 = parede.
            if face < mesh.classifications.count && mesh.classifications[face] == 1 {
                wallDirections.append(direction)
                wallWeights.append(weight)
            }
        }

        var wallArea: Float = 0
        for weight in wallWeights {
            wallArea += weight
        }
        // Com pelo menos 1 m² de parede classificada, confia nela; senão, usa tudo que é vertical.
        if wallArea >= 1 {
            return angle(directions: wallDirections, weights: wallWeights)
        }
        return angle(directions: verticalDirections, weights: verticalWeights)
    }

    /// Caixa que envolve os pontos depois de girados pelo ângulo dado.
    /// - Parameter positions: 3 floats por ponto.
    public static func alignedBounds(positions: [Float], angle: Float) -> (min: SIMD3<Float>, max: SIMD3<Float>)? {
        if positions.count < 3 {
            return nil
        }
        var lower = SIMD3<Float>(repeating: Float.greatestFiniteMagnitude)
        var upper = SIMD3<Float>(repeating: -Float.greatestFiniteMagnitude)
        var offset = 0
        while offset + 2 < positions.count {
            let point = rotate(SIMD3<Float>(positions[offset], positions[offset + 1], positions[offset + 2]), angle: angle)
            if point.x.isFinite && point.y.isFinite && point.z.isFinite {
                lower = simd_min(lower, point)
                upper = simd_max(upper, point)
            }
            offset += 3
        }
        if lower.x > upper.x {
            return nil
        }
        return (lower, upper)
    }
}
