import Foundation
import SwiftUI
import simd
import ShioriMapCoreSwift
#if canImport(UIKit)
import UIKit
import QuartzCore
#endif
#if canImport(SceneKit)
import SceneKit
#endif
#if canImport(Metal)
import Metal
#endif

// MARK: - Vehicle 3D Model Storage (`Documents/UserData/VehicleModels/`, auto-included in `.sbak` backups)

public enum SHVehicleModelStore {
    public static var modelsDirectory: URL {
        let dir = BackupManager.userDataDirectory.appendingPathComponent("VehicleModels", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    public static func fileURL(for fileName: String?) -> URL? {
        guard let fileName, !fileName.isEmpty else { return nil }
        let safe = URL(fileURLWithPath: fileName).lastPathComponent
        let url = modelsDirectory.appendingPathComponent(safe)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    #if canImport(UIKit)
    public static func loadPuckImage(fileName: String?) -> UIImage? {
        guard let url = fileURL(for: fileName),
              let data = try? Data(contentsOf: url),
              let raw = UIImage(data: data),
              let cg = raw.cgImage else {
            return nil
        }
        return UIImage(cgImage: cg, scale: 3.0, orientation: .up)
    }

    @MainActor
    public static func importGLB(
        from sourceURL: URL,
        profileID: UUID,
        yawOffsetDeg: Int
    ) throws -> (modelFileName: String, puckFileName: String, scene: SCNScene, puckImage: UIImage) {
        let accessed = sourceURL.startAccessingSecurityScopedResource()
        defer { if accessed { sourceURL.stopAccessingSecurityScopedResource() } }

        let data = try Data(contentsOf: sourceURL)
        let scene = try SHVehicleGLBLoader.loadScene(from: data)

        let modelName = "\(profileID.uuidString).glb"
        let dstURL = modelsDirectory.appendingPathComponent(modelName)
        try data.write(to: dstURL, options: .atomic)

        let puckImage = SHVehicleTopDownPuckRenderer.renderTopDownPuck(from: scene, yawOffsetDeg: yawOffsetDeg)
        let puckName = "\(profileID.uuidString)_puck.png"
        let puckURL = modelsDirectory.appendingPathComponent(puckName)
        if let png = puckImage.pngData() {
            try png.write(to: puckURL, options: .atomic)
        }
        return (modelName, puckName, scene, puckImage)
    }

    @MainActor
    public static func regenerateTopDownPuck(
        modelFileName: String,
        profileID: UUID,
        yawOffsetDeg: Int
    ) -> (puckFileName: String, puckImage: UIImage)? {
        guard let url = fileURL(for: modelFileName),
              let data = try? Data(contentsOf: url),
              let scene = try? SHVehicleGLBLoader.loadScene(from: data) else {
            return nil
        }
        let puckImage = SHVehicleTopDownPuckRenderer.renderTopDownPuck(from: scene, yawOffsetDeg: yawOffsetDeg)
        let puckName = "\(profileID.uuidString)_puck.png"
        let puckURL = modelsDirectory.appendingPathComponent(puckName)
        if let png = puckImage.pngData() {
            try? png.write(to: puckURL, options: .atomic)
        }
        return (puckName, puckImage)
    }
    #endif

    public static func deleteAssets(modelFileName: String?, puckFileName: String?) {
        if let url = fileURL(for: modelFileName) {
            try? FileManager.default.removeItem(at: url)
        }
        if let url = fileURL(for: puckFileName) {
            try? FileManager.default.removeItem(at: url)
        }
    }
}

// MARK: - Pure-Swift Binary glTF 2.0 (.glb) -> SceneKit Loader (Zero External Dependencies)

public enum SHGLBLoaderError: LocalizedError {
    case invalidHeader
    case unsupportedVersion(UInt32)
    case missingJsonChunk
    case malformedJson
    case noGeometryFound

    public var errorDescription: String? {
        switch self {
        case .invalidHeader: return "這不是有效的 .glb (glTF 2.0 Binary) 模型檔案。"
        case .unsupportedVersion(let v): return "不支援的 glTF 版本（v\(v)），請匯出為 glTF 2.0 (.glb)。"
        case .missingJsonChunk: return ".glb 檔案缺少 JSON 結構資料區塊。"
        case .malformedJson: return ".glb 模型中繼資料解析失敗。"
        case .noGeometryFound: return "模型內未找到可顯示的 3D 網格幾何體。"
        }
    }
}

#if canImport(SceneKit) && canImport(UIKit)
@MainActor
public enum SHVehicleGLBLoader {
    public static let vehicleContainerNodeName = "ShioriVehicleModelRoot"

    private struct GLTFDoc: Decodable {
        struct SceneObj: Decodable { let nodes: [Int]? }
        struct NodeObj: Decodable {
            let name: String?
            let mesh: Int?
            let children: [Int]?
            let matrix: [Float]?
            let translation: [Float]?
            let rotation: [Float]?
            let scale: [Float]?
        }
        struct MeshObj: Decodable {
            let name: String?
            let primitives: [PrimitiveObj]
        }
        struct PrimitiveObj: Decodable {
            let attributes: [String: Int]
            let indices: Int?
            let material: Int?
            let mode: Int?
        }
        struct AccessorObj: Decodable {
            let bufferView: Int?
            let byteOffset: Int?
            let componentType: Int
            let normalized: Bool?
            let count: Int
            let type: String
        }
        struct BufferViewObj: Decodable {
            let buffer: Int
            let byteOffset: Int?
            let byteLength: Int
            let byteStride: Int?
        }
        struct MaterialObj: Decodable {
            struct PBR: Decodable {
                struct TexInfo: Decodable { let index: Int }
                let baseColorFactor: [Float]?
                let baseColorTexture: TexInfo?
                let metallicFactor: Float?
                let roughnessFactor: Float?
            }
            let name: String?
            let pbrMetallicRoughness: PBR?
            let emissiveFactor: [Float]?
            let alphaMode: String?
            let doubleSided: Bool?
        }
        struct TextureObj: Decodable { let source: Int? }
        struct ImageObj: Decodable {
            let bufferView: Int?
            let mimeType: String?
            let uri: String?
        }

        let scene: Int?
        let scenes: [SceneObj]?
        let nodes: [NodeObj]?
        let meshes: [MeshObj]?
        let accessors: [AccessorObj]?
        let bufferViews: [BufferViewObj]?
        let materials: [MaterialObj]?
        let textures: [TextureObj]?
        let images: [ImageObj]?
    }

    public static func loadScene(fromURL url: URL) throws -> SCNScene {
        let data = try Data(contentsOf: url)
        return try loadScene(from: data)
    }

    public static func loadScene(from data: Data) throws -> SCNScene {
        guard data.count >= 20 else { throw SHGLBLoaderError.invalidHeader }
        let magic = readUInt32LE(data, at: 0)
        guard magic == 0x46546C67 else { throw SHGLBLoaderError.invalidHeader } // "glTF"
        let version = readUInt32LE(data, at: 4)
        guard version == 2 else { throw SHGLBLoaderError.unsupportedVersion(version) }

        var offset = 12
        var jsonChunk: Data?
        var binChunk = Data()

        while offset + 8 <= data.count {
            let chunkLen = Int(readUInt32LE(data, at: offset))
            let chunkType = readUInt32LE(data, at: offset + 4)
            let payloadStart = offset + 8
            let payloadEnd = payloadStart + chunkLen
            guard chunkLen >= 0, payloadEnd <= data.count else { break }
            if chunkType == 0x4E4F534A { // "JSON"
                jsonChunk = data.subdata(in: payloadStart..<payloadEnd)
            } else if chunkType == 0x004E4942 { // "BIN\0"
                binChunk = data.subdata(in: payloadStart..<payloadEnd)
            }
            offset = payloadEnd
        }

        guard let jsonChunk else { throw SHGLBLoaderError.missingJsonChunk }
        let doc: GLTFDoc
        do {
            doc = try JSONDecoder().decode(GLTFDoc.self, from: jsonChunk)
        } catch {
            throw SHGLBLoaderError.malformedJson
        }

        let accessors = doc.accessors ?? []
        let bufferViews = doc.bufferViews ?? []
        let meshes = doc.meshes ?? []
        let nodes = doc.nodes ?? []

        // Pre-decode embedded textures (PNG / JPEG / WebP)
        var decodedImages: [Int: UIImage] = [:]
        if let images = doc.images {
            for (idx, img) in images.enumerated() {
                if let bvIdx = img.bufferView, bvIdx >= 0, bvIdx < bufferViews.count {
                    let bv = bufferViews[bvIdx]
                    let start = bv.byteOffset ?? 0
                    let end = start + bv.byteLength
                    if start >= 0, end <= binChunk.count,
                       let uiImg = UIImage(data: binChunk.subdata(in: start..<end)) {
                        decodedImages[idx] = uiImg
                    }
                } else if let uri = img.uri, let commaRange = uri.range(of: "base64,") {
                    let b64 = String(uri[commaRange.upperBound...])
                    if let raw = Data(base64Encoded: b64), let uiImg = UIImage(data: raw) {
                        decodedImages[idx] = uiImg
                    }
                }
            }
        }

        // Pre-build SceneKit PBR materials
        let scnMaterials: [SCNMaterial] = (doc.materials ?? []).map { mat in
            let m = SCNMaterial()
            m.lightingModel = .physicallyBased
            m.isDoubleSided = mat.doubleSided ?? false
            if let pbr = mat.pbrMetallicRoughness {
                let factor = pbr.baseColorFactor ?? [1, 1, 1, 1]
                let r = CGFloat(factor.count > 0 ? factor[0] : 1)
                let g = CGFloat(factor.count > 1 ? factor[1] : 1)
                let b = CGFloat(factor.count > 2 ? factor[2] : 1)
                let a = CGFloat(factor.count > 3 ? factor[3] : 1)
                if let texIdx = pbr.baseColorTexture?.index,
                   let textures = doc.textures,
                   texIdx >= 0, texIdx < textures.count,
                   let srcIdx = textures[texIdx].source,
                   let uiImg = decodedImages[srcIdx] {
                    m.diffuse.contents = uiImg
                    m.diffuse.wrapS = .repeat
                    m.diffuse.wrapT = .repeat
                    if factor.count >= 4 && a < 0.99 {
                        m.transparency = a
                    }
                } else {
                    m.diffuse.contents = UIColor(red: r, green: g, blue: b, alpha: a)
                }
                m.metalness.contents = NSNumber(value: pbr.metallicFactor ?? 0.25)
                m.roughness.contents = NSNumber(value: pbr.roughnessFactor ?? 0.55)
            } else {
                m.diffuse.contents = UIColor(white: 0.85, alpha: 1.0)
                m.metalness.contents = NSNumber(value: 0.2)
                m.roughness.contents = NSNumber(value: 0.5)
            }
            if let em = mat.emissiveFactor, em.count >= 3, (em[0] > 0.01 || em[1] > 0.01 || em[2] > 0.01) {
                m.emission.contents = UIColor(red: CGFloat(em[0]), green: CGFloat(em[1]), blue: CGFloat(em[2]), alpha: 1.0)
            }
            if mat.alphaMode == "BLEND" {
                m.transparencyMode = .aOne
                m.writesToDepthBuffer = false
            }
            return m
        }

        let defaultMaterial: SCNMaterial = {
            let m = SCNMaterial()
            m.lightingModel = .physicallyBased
            m.diffuse.contents = UIColor(red: 0.82, green: 0.86, blue: 0.92, alpha: 1.0)
            m.metalness.contents = NSNumber(value: 0.35)
            m.roughness.contents = NSNumber(value: 0.45)
            return m
        }()

        // Build SCNNode tree recursively
        var builtGeometryCount = 0

        func buildPrimitiveNode(_ prim: GLTFDoc.PrimitiveObj) -> SCNNode? {
            let mode = prim.mode ?? 4 // 4 = TRIANGLES
            guard mode == 4 else { return nil }
            guard let posIdx = prim.attributes["POSITION"],
                  posIdx >= 0, posIdx < accessors.count else { return nil }
            guard let posFloats = readFloatVectors(accessor: accessors[posIdx], bufferViews: bufferViews, bin: binChunk, expectedComponents: 3),
                  !posFloats.isEmpty else { return nil }
            let vertexCount = posFloats.count / 3
            guard vertexCount >= 3 else { return nil }

            var sources: [SCNGeometrySource] = []
            let posData = posFloats.withUnsafeBufferPointer { Data(buffer: $0) }
            sources.append(SCNGeometrySource(
                data: posData,
                semantic: .vertex,
                vectorCount: vertexCount,
                usesFloatComponents: true,
                componentsPerVector: 3,
                bytesPerComponent: 4,
                dataOffset: 0,
                dataStride: 12
            ))

            // Indices (or sequential non-indexed)
            let indicesU32: [UInt32]
            if let idxAccIdx = prim.indices, idxAccIdx >= 0, idxAccIdx < accessors.count {
                indicesU32 = readIndices(accessor: accessors[idxAccIdx], bufferViews: bufferViews, bin: binChunk)
            } else {
                indicesU32 = (0..<UInt32(vertexCount)).map { $0 }
            }
            guard indicesU32.count >= 3 else { return nil }

            // Normals (use provided or synthesize smooth vertex normals)
            let normalFloats: [Float]
            if let nIdx = prim.attributes["NORMAL"], nIdx >= 0, nIdx < accessors.count,
               let parsed = readFloatVectors(accessor: accessors[nIdx], bufferViews: bufferViews, bin: binChunk, expectedComponents: 3),
               parsed.count == vertexCount * 3 {
                normalFloats = parsed
            } else {
                normalFloats = computeSmoothNormals(positions: posFloats, indices: indicesU32)
            }
            let normData = normalFloats.withUnsafeBufferPointer { Data(buffer: $0) }
            sources.append(SCNGeometrySource(
                data: normData,
                semantic: .normal,
                vectorCount: vertexCount,
                usesFloatComponents: true,
                componentsPerVector: 3,
                bytesPerComponent: 4,
                dataOffset: 0,
                dataStride: 12
            ))

            // Optional TEXCOORD_0
            if let uvIdx = prim.attributes["TEXCOORD_0"], uvIdx >= 0, uvIdx < accessors.count,
               let uvFloats = readFloatVectors(accessor: accessors[uvIdx], bufferViews: bufferViews, bin: binChunk, expectedComponents: 2),
               uvFloats.count == vertexCount * 2 {
                let uvData = uvFloats.withUnsafeBufferPointer { Data(buffer: $0) }
                sources.append(SCNGeometrySource(
                    data: uvData,
                    semantic: .texcoord,
                    vectorCount: vertexCount,
                    usesFloatComponents: true,
                    componentsPerVector: 2,
                    bytesPerComponent: 4,
                    dataOffset: 0,
                    dataStride: 8
                ))
            }

            // Optional COLOR_0
            if let colIdx = prim.attributes["COLOR_0"], colIdx >= 0, colIdx < accessors.count {
                let compCount = (accessors[colIdx].type == "VEC4") ? 4 : 3
                if let colFloats = readFloatVectors(accessor: accessors[colIdx], bufferViews: bufferViews, bin: binChunk, expectedComponents: compCount),
                   colFloats.count == vertexCount * compCount {
                    let colData = colFloats.withUnsafeBufferPointer { Data(buffer: $0) }
                    sources.append(SCNGeometrySource(
                        data: colData,
                        semantic: .color,
                        vectorCount: vertexCount,
                        usesFloatComponents: true,
                        componentsPerVector: compCount,
                        bytesPerComponent: 4,
                        dataOffset: 0,
                        dataStride: compCount * 4
                    ))
                }
            }

            let indexData = indicesU32.withUnsafeBufferPointer { Data(buffer: $0) }
            let element = SCNGeometryElement(
                data: indexData,
                primitiveType: .triangles,
                primitiveCount: indicesU32.count / 3,
                bytesPerIndex: 4
            )
            let geom = SCNGeometry(sources: sources, elements: [element])
            if let matIdx = prim.material, matIdx >= 0, matIdx < scnMaterials.count {
                geom.materials = [scnMaterials[matIdx]]
            } else {
                geom.materials = [defaultMaterial]
            }
            builtGeometryCount += 1
            return SCNNode(geometry: geom)
        }

        func buildNode(_ nodeIdx: Int, depth: Int) -> SCNNode {
            let scnNode = SCNNode()
            guard depth < 64, nodeIdx >= 0, nodeIdx < nodes.count else { return scnNode }
            let n = nodes[nodeIdx]
            scnNode.name = n.name

            if let m = n.matrix, m.count == 16 {
                scnNode.transform = SCNMatrix4(
                    m11: m[0], m12: m[1], m13: m[2], m14: m[3],
                    m21: m[4], m22: m[5], m23: m[6], m24: m[7],
                    m31: m[8], m32: m[9], m33: m[10], m34: m[11],
                    m41: m[12], m42: m[13], m43: m[14], m44: m[15]
                )
            } else {
                if let t = n.translation, t.count >= 3 {
                    scnNode.position = SCNVector3(t[0], t[1], t[2])
                }
                if let r = n.rotation, r.count >= 4 {
                    scnNode.orientation = SCNQuaternion(r[0], r[1], r[2], r[3])
                }
                if let s = n.scale, s.count >= 3 {
                    scnNode.scale = SCNVector3(s[0], s[1], s[2])
                }
            }

            if let meshIdx = n.mesh, meshIdx >= 0, meshIdx < meshes.count {
                for prim in meshes[meshIdx].primitives {
                    if let pNode = buildPrimitiveNode(prim) {
                        scnNode.addChildNode(pNode)
                    }
                }
            }
            for childIdx in (n.children ?? []) {
                scnNode.addChildNode(buildNode(childIdx, depth: depth + 1))
            }
            return scnNode
        }

        let modelPivot = SCNNode()
        modelPivot.name = vehicleContainerNodeName

        let contentRoot = SCNNode()
        let rootIndices: [Int]
        if let scenes = doc.scenes, !scenes.isEmpty {
            let scIdx = min(max(0, doc.scene ?? 0), scenes.count - 1)
            rootIndices = scenes[scIdx].nodes ?? []
        } else {
            rootIndices = Array(nodes.indices)
        }
        for idx in rootIndices {
            contentRoot.addChildNode(buildNode(idx, depth: 0))
        }
        guard builtGeometryCount > 0 else { throw SHGLBLoaderError.noGeometryFound }

        // Compute exact world-space AABB across all geometry subnodes so nested GLB transforms
        // never leave tires floating above the pedestal or clip off-center!
        let (bMin, bMax) = computeExactWorldBounds(of: contentRoot)
        let sizeX = max(1e-4, bMax.x - bMin.x)
        let sizeY = max(1e-4, bMax.y - bMin.y)
        let sizeZ = max(1e-4, bMax.z - bMin.z)
        let maxDim = max(sizeX, max(sizeY, sizeZ))
        let scaleFactor: Float = 2.15 / maxDim
        let cx = (bMin.x + bMax.x) * 0.5
        let cz = (bMin.z + bMax.z) * 0.5

        contentRoot.scale = SCNVector3(scaleFactor, scaleFactor, scaleFactor)
        contentRoot.position = SCNVector3(-cx * scaleFactor, -bMin.y * scaleFactor, -cz * scaleFactor)
        modelPivot.addChildNode(contentRoot)

        let scene = SCNScene()
        scene.rootNode.addChildNode(modelPivot)
        installStudioLighting(in: scene)
        return scene
    }

    /// Computes accurate transformed AABB across all child geometry nodes in `root`'s coordinate space.
    public static func computeExactWorldBounds(of root: SCNNode) -> (min: SCNVector3, max: SCNVector3) {
        var minV = SIMD3<Float>(repeating: Float.greatestFiniteMagnitude)
        var maxV = SIMD3<Float>(repeating: -Float.greatestFiniteMagnitude)
        var found = false

        func walk(_ node: SCNNode) {
            if node.geometry != nil {
                let (lMin, lMax) = node.boundingBox
                let xs = [lMin.x, lMax.x]
                let ys = [lMin.y, lMax.y]
                let zs = [lMin.z, lMax.z]
                for x in xs {
                    for y in ys {
                        for z in zs {
                            let p = node.simdConvertPosition(SIMD3<Float>(x, y, z), to: root)
                            minV = simd_min(minV, p)
                            maxV = simd_max(maxV, p)
                            found = true
                        }
                    }
                }
            }
            for child in node.childNodes {
                walk(child)
            }
        }
        walk(root)
        if !found {
            return root.boundingBox
        }
        return (SCNVector3(minV.x, minV.y, minV.z), SCNVector3(maxV.x, maxV.y, maxV.z))
    }

    public static func installStudioLighting(in scene: SCNScene) {
        // Soft studio IBL reflection map so metallic car paint & glass catch realistic showroom highlights
        scene.lightingEnvironment.contents = makeStudioEnvironmentTexture()
        scene.lightingEnvironment.intensity = 1.05

        let ambient = SCNNode()
        ambient.light = SCNLight()
        ambient.light?.type = .ambient
        ambient.light?.intensity = 520
        ambient.light?.color = UIColor(red: 0.92, green: 0.95, blue: 1.0, alpha: 1.0)
        scene.rootNode.addChildNode(ambient)

        // Warm showroom key light (front-right 3/4)
        let key = SCNNode()
        key.light = SCNLight()
        key.light?.type = .directional
        key.light?.intensity = 1380
        key.light?.color = UIColor(red: 1.0, green: 0.98, blue: 0.95, alpha: 1.0)
        key.eulerAngles = SCNVector3(-Float.pi * 0.32, Float.pi * 0.24, 0)
        scene.rootNode.addChildNode(key)

        // Cool rim/backlight to sculpt body edges
        let fill = SCNNode()
        fill.light = SCNLight()
        fill.light?.type = .directional
        fill.light?.intensity = 680
        fill.light?.color = UIColor(red: 0.72, green: 0.87, blue: 1.0, alpha: 1.0)
        fill.eulerAngles = SCNVector3(-Float.pi * 0.18, -Float.pi * 0.76, 0)
        scene.rootNode.addChildNode(fill)

        // Overhead showroom softbox
        let top = SCNNode()
        top.light = SCNLight()
        top.light?.type = .directional
        top.light?.intensity = 520
        top.light?.color = UIColor(white: 1.0, alpha: 1.0)
        top.eulerAngles = SCNVector3(-Float.pi * 0.48, 0, 0)
        scene.rootNode.addChildNode(top)
    }

    private static func makeStudioEnvironmentTexture() -> UIImage {
        let size = CGSize(width: 256, height: 128)
        let renderer = UIGraphicsImageRenderer(size: size)
        return renderer.image { ctx in
            let cg = ctx.cgContext
            let colors = [
                UIColor(red: 0.95, green: 0.97, blue: 1.0, alpha: 1.0).cgColor,
                UIColor(red: 0.36, green: 0.44, blue: 0.56, alpha: 1.0).cgColor,
                UIColor(red: 0.16, green: 0.21, blue: 0.29, alpha: 1.0).cgColor,
                UIColor(red: 0.08, green: 0.11, blue: 0.16, alpha: 1.0).cgColor
            ] as CFArray
            let locs: [CGFloat] = [0.0, 0.34, 0.54, 1.0]
            if let grad = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: locs) {
                cg.drawLinearGradient(grad, start: .zero, end: CGPoint(x: 0, y: size.height), options: [])
            }
            // Overhead softbox reflection strip
            cg.setFillColor(UIColor.white.withAlphaComponent(0.92).cgColor)
            cg.fill(CGRect(x: 34, y: 12, width: 188, height: 14))
        }
    }

    /// Generates a sleek procedural matte-black 3D template silhouette (`Car` / `BigBike` / `Scooter`)
    /// displayed in Vehicle Management whenever a saved vehicle has no custom `.glb` imported yet.
    public static func makeDefaultBlackTemplateScene(for vehicleMode: SHVehicleMode) -> SCNScene {
        let bodyMat = SCNMaterial()
        bodyMat.lightingModel = .physicallyBased
        bodyMat.diffuse.contents = UIColor(red: 0.11, green: 0.13, blue: 0.17, alpha: 1.0)
        bodyMat.metalness.contents = NSNumber(value: 0.36)
        bodyMat.roughness.contents = NSNumber(value: 0.42)

        let glassMat = SCNMaterial()
        glassMat.lightingModel = .physicallyBased
        glassMat.diffuse.contents = UIColor(red: 0.05, green: 0.07, blue: 0.11, alpha: 1.0)
        glassMat.metalness.contents = NSNumber(value: 0.80)
        glassMat.roughness.contents = NSNumber(value: 0.12)

        let tireMat = SCNMaterial()
        tireMat.lightingModel = .physicallyBased
        tireMat.diffuse.contents = UIColor(red: 0.06, green: 0.07, blue: 0.09, alpha: 1.0)
        tireMat.metalness.contents = NSNumber(value: 0.08)
        tireMat.roughness.contents = NSNumber(value: 0.86)

        let rimMat = SCNMaterial()
        rimMat.lightingModel = .physicallyBased
        rimMat.diffuse.contents = UIColor(red: 0.28, green: 0.33, blue: 0.40, alpha: 1.0)
        rimMat.metalness.contents = NSNumber(value: 0.78)
        rimMat.roughness.contents = NSNumber(value: 0.28)

        let headLightMat = SCNMaterial()
        headLightMat.lightingModel = .physicallyBased
        headLightMat.diffuse.contents = UIColor(red: 0.85, green: 0.94, blue: 1.0, alpha: 1.0)
        headLightMat.emission.contents = UIColor(red: 0.72, green: 0.88, blue: 1.0, alpha: 1.0)

        let tailLightMat = SCNMaterial()
        tailLightMat.lightingModel = .physicallyBased
        tailLightMat.diffuse.contents = UIColor(red: 0.85, green: 0.18, blue: 0.22, alpha: 1.0)
        tailLightMat.emission.contents = UIColor(red: 0.80, green: 0.12, blue: 0.16, alpha: 1.0)

        let contentRoot = SCNNode()

        func addBox(w: CGFloat, h: CGFloat, l: CGFloat, chamfer: CGFloat, mat: SCNMaterial, pos: SCNVector3, rotX: Float = 0) {
            let g = SCNBox(width: w, height: h, length: l, chamferRadius: chamfer)
            g.materials = [mat]
            let n = SCNNode(geometry: g)
            n.position = pos
            n.eulerAngles = SCNVector3(rotX, 0, 0)
            contentRoot.addChildNode(n)
        }

        func addWheel(radius: CGFloat, width: CGFloat, pos: SCNVector3) {
            let wheelGroup = SCNNode()
            wheelGroup.position = pos
            let tire = SCNCylinder(radius: radius, height: width)
            tire.materials = [tireMat]
            let tireNode = SCNNode(geometry: tire)
            tireNode.eulerAngles = SCNVector3(0, 0, Float.pi * 0.5)
            wheelGroup.addChildNode(tireNode)

            let rim = SCNCylinder(radius: radius * 0.58, height: width + 0.014)
            rim.materials = [rimMat]
            let rimNode = SCNNode(geometry: rim)
            rimNode.eulerAngles = SCNVector3(0, 0, Float.pi * 0.5)
            wheelGroup.addChildNode(rimNode)
            contentRoot.addChildNode(wheelGroup)
        }

        switch vehicleMode {
        case .car:
            // Sleek matte-black coupe/sedan silhouette (front towards -Z)
            addBox(w: 1.08, h: 0.36, l: 2.38, chamfer: 0.11, mat: bodyMat, pos: SCNVector3(0, 0.36, 0))
            addBox(w: 1.02, h: 0.16, l: 0.78, chamfer: 0.07, mat: bodyMat, pos: SCNVector3(0, 0.50, -0.70), rotX: 0.10)
            addBox(w: 0.90, h: 0.34, l: 1.16, chamfer: 0.13, mat: glassMat, pos: SCNVector3(0, 0.67, 0.08))
            addBox(w: 0.84, h: 0.07, l: 0.90, chamfer: 0.03, mat: bodyMat, pos: SCNVector3(0, 0.83, 0.08))
            // Side mirrors
            addBox(w: 0.16, h: 0.07, l: 0.10, chamfer: 0.02, mat: bodyMat, pos: SCNVector3(-0.56, 0.58, -0.30))
            addBox(w: 0.16, h: 0.07, l: 0.10, chamfer: 0.02, mat: bodyMat, pos: SCNVector3(0.56, 0.58, -0.30))
            // DRL & Tail light bars
            addBox(w: 0.88, h: 0.045, l: 0.04, chamfer: 0.015, mat: headLightMat, pos: SCNVector3(0, 0.40, -1.18))
            addBox(w: 0.92, h: 0.05, l: 0.04, chamfer: 0.015, mat: tailLightMat, pos: SCNVector3(0, 0.43, 1.18))
            // Four wheels resting at Y = 0
            addWheel(radius: 0.22, width: 0.16, pos: SCNVector3(-0.50, 0.22, -0.72))
            addWheel(radius: 0.22, width: 0.16, pos: SCNVector3(0.50, 0.22, -0.72))
            addWheel(radius: 0.22, width: 0.16, pos: SCNVector3(-0.50, 0.22, 0.72))
            addWheel(radius: 0.22, width: 0.16, pos: SCNVector3(0.50, 0.22, 0.72))

        case .bigBike:
            // Sport / Naked superbike silhouette (front towards -Z)
            addWheel(radius: 0.34, width: 0.16, pos: SCNVector3(0, 0.34, -0.76))
            addWheel(radius: 0.34, width: 0.20, pos: SCNVector3(0, 0.34, 0.74))
            // Engine & chassis core
            addBox(w: 0.34, h: 0.42, l: 0.94, chamfer: 0.08, mat: bodyMat, pos: SCNVector3(0, 0.52, 0.02))
            // Sculpted fuel tank
            addBox(w: 0.38, h: 0.26, l: 0.62, chamfer: 0.11, mat: bodyMat, pos: SCNVector3(0, 0.86, -0.18), rotX: 0.14)
            // Rider seat & upswept tail cowl
            addBox(w: 0.28, h: 0.14, l: 0.72, chamfer: 0.06, mat: bodyMat, pos: SCNVector3(0, 0.82, 0.46), rotX: -0.20)
            // Front forks & fairing cowl
            for side: Float in [-0.11, 0.11] {
                let fork = SCNCylinder(radius: 0.032, height: 0.78)
                fork.materials = [rimMat]
                let fNode = SCNNode(geometry: fork)
                fNode.position = SCNVector3(side, 0.66, -0.60)
                fNode.eulerAngles = SCNVector3(-0.42, 0, 0)
                contentRoot.addChildNode(fNode)
            }
            addBox(w: 0.30, h: 0.30, l: 0.36, chamfer: 0.09, mat: bodyMat, pos: SCNVector3(0, 0.90, -0.58), rotX: 0.30)
            addBox(w: 0.24, h: 0.20, l: 0.05, chamfer: 0.02, mat: glassMat, pos: SCNVector3(0, 1.07, -0.56), rotX: -0.55)
            // Handlebars
            let bar = SCNCylinder(radius: 0.024, height: 0.74)
            bar.materials = [rimMat]
            let barNode = SCNNode(geometry: bar)
            barNode.position = SCNVector3(0, 0.99, -0.45)
            barNode.eulerAngles = SCNVector3(0, 0, Float.pi * 0.5)
            contentRoot.addChildNode(barNode)
            // Headlight & tail LED
            addBox(w: 0.18, h: 0.08, l: 0.04, chamfer: 0.02, mat: headLightMat, pos: SCNVector3(0, 0.88, -0.77))
            addBox(w: 0.14, h: 0.05, l: 0.04, chamfer: 0.015, mat: tailLightMat, pos: SCNVector3(0, 0.90, 0.83))

        case .scooter:
            // Sleek urban Taiwan scooter silhouette (front towards -Z)
            addWheel(radius: 0.24, width: 0.13, pos: SCNVector3(0, 0.24, -0.64))
            addWheel(radius: 0.24, width: 0.15, pos: SCNVector3(0, 0.24, 0.62))
            // Step-through floorboard
            addBox(w: 0.44, h: 0.12, l: 1.06, chamfer: 0.04, mat: bodyMat, pos: SCNVector3(0, 0.28, -0.02))
            // Front leg-shield apron
            addBox(w: 0.46, h: 0.68, l: 0.32, chamfer: 0.09, mat: bodyMat, pos: SCNVector3(0, 0.64, -0.52), rotX: -0.22)
            // Rear body & contoured seat
            addBox(w: 0.44, h: 0.38, l: 0.88, chamfer: 0.10, mat: bodyMat, pos: SCNVector3(0, 0.56, 0.38))
            addBox(w: 0.36, h: 0.13, l: 0.80, chamfer: 0.06, mat: glassMat, pos: SCNVector3(0, 0.78, 0.34))
            // Handlebar cowl & bars
            addBox(w: 0.36, h: 0.14, l: 0.20, chamfer: 0.05, mat: bodyMat, pos: SCNVector3(0, 1.00, -0.44))
            let bar = SCNCylinder(radius: 0.022, height: 0.68)
            bar.materials = [rimMat]
            let barNode = SCNNode(geometry: bar)
            barNode.position = SCNVector3(0, 1.00, -0.44)
            barNode.eulerAngles = SCNVector3(0, 0, Float.pi * 0.5)
            contentRoot.addChildNode(barNode)
            // Headlight & tail light
            addBox(w: 0.22, h: 0.10, l: 0.04, chamfer: 0.02, mat: headLightMat, pos: SCNVector3(0, 0.72, -0.70))
            addBox(w: 0.24, h: 0.07, l: 0.04, chamfer: 0.02, mat: tailLightMat, pos: SCNVector3(0, 0.68, 0.83))
        }

        // Normalize identically to GLB models (center XZ at 0, bottom at Y = 0, maxDim = 2.15)
        let (bMin, bMax) = computeExactWorldBounds(of: contentRoot)
        let sizeX = max(1e-4, bMax.x - bMin.x)
        let sizeY = max(1e-4, bMax.y - bMin.y)
        let sizeZ = max(1e-4, bMax.z - bMin.z)
        let scaleFactor: Float = 2.15 / max(sizeX, max(sizeY, sizeZ))
        let cx = (bMin.x + bMax.x) * 0.5
        let cz = (bMin.z + bMax.z) * 0.5
        contentRoot.scale = SCNVector3(scaleFactor, scaleFactor, scaleFactor)
        contentRoot.position = SCNVector3(-cx * scaleFactor, -bMin.y * scaleFactor, -cz * scaleFactor)

        let modelPivot = SCNNode()
        modelPivot.name = vehicleContainerNodeName
        modelPivot.addChildNode(contentRoot)

        let scene = SCNScene()
        scene.rootNode.addChildNode(modelPivot)
        installStudioLighting(in: scene)
        return scene
    }

    // MARK: - Binary Buffer Readers

    private static func readUInt32LE(_ data: Data, at offset: Int) -> UInt32 {
        let b0 = UInt32(data[offset])
        let b1 = UInt32(data[offset + 1]) << 8
        let b2 = UInt32(data[offset + 2]) << 16
        let b3 = UInt32(data[offset + 3]) << 24
        return b0 | b1 | b2 | b3
    }

    private static func readUInt16LE(_ data: Data, at offset: Int) -> UInt16 {
        UInt16(data[offset]) | (UInt16(data[offset + 1]) << 8)
    }

    private static func readFloat32LE(_ data: Data, at offset: Int) -> Float {
        Float(bitPattern: readUInt32LE(data, at: offset))
    }

    private static func componentByteSize(_ componentType: Int) -> Int {
        switch componentType {
        case 5120, 5121: return 1 // BYTE / UBYTE
        case 5122, 5123: return 2 // SHORT / USHORT
        case 5125, 5126: return 4 // UINT / FLOAT
        default: return 4
        }
    }

    private static func readComponentAsFloat(_ data: Data, at offset: Int, componentType: Int, normalized: Bool) -> Float {
        switch componentType {
        case 5126:
            return readFloat32LE(data, at: offset)
        case 5121: // UNSIGNED_BYTE
            let v = Float(data[offset])
            return normalized ? (v / 255.0) : v
        case 5120: // BYTE
            let v = Float(Int8(bitPattern: data[offset]))
            return normalized ? max(-1.0, v / 127.0) : v
        case 5123: // UNSIGNED_SHORT
            let v = Float(readUInt16LE(data, at: offset))
            return normalized ? (v / 65535.0) : v
        case 5122: // SHORT
            let v = Float(Int16(bitPattern: readUInt16LE(data, at: offset)))
            return normalized ? max(-1.0, v / 32767.0) : v
        case 5125: // UNSIGNED_INT
            return Float(readUInt32LE(data, at: offset))
        default:
            return 0
        }
    }

    private static func readFloatVectors(
        accessor: GLTFDoc.AccessorObj,
        bufferViews: [GLTFDoc.BufferViewObj],
        bin: Data,
        expectedComponents: Int
    ) -> [Float]? {
        guard let bvIdx = accessor.bufferView, bvIdx >= 0, bvIdx < bufferViews.count else { return nil }
        let bv = bufferViews[bvIdx]
        let compBytes = componentByteSize(accessor.componentType)
        let elemSize = compBytes * expectedComponents
        let stride = max(elemSize, bv.byteStride ?? elemSize)
        let baseOffset = (bv.byteOffset ?? 0) + (accessor.byteOffset ?? 0)
        guard baseOffset >= 0, accessor.count > 0 else { return nil }
        let lastByte = baseOffset + (accessor.count - 1) * stride + elemSize
        guard lastByte <= bin.count else { return nil }

        let norm = accessor.normalized ?? false
        var out = [Float](repeating: 0, count: accessor.count * expectedComponents)
        for i in 0..<accessor.count {
            let rowStart = baseOffset + i * stride
            for c in 0..<expectedComponents {
                out[i * expectedComponents + c] = readComponentAsFloat(
                    bin,
                    at: rowStart + c * compBytes,
                    componentType: accessor.componentType,
                    normalized: norm
                )
            }
        }
        return out
    }

    private static func readIndices(
        accessor: GLTFDoc.AccessorObj,
        bufferViews: [GLTFDoc.BufferViewObj],
        bin: Data
    ) -> [UInt32] {
        guard let bvIdx = accessor.bufferView, bvIdx >= 0, bvIdx < bufferViews.count else { return [] }
        let bv = bufferViews[bvIdx]
        let compBytes = componentByteSize(accessor.componentType)
        let stride = max(compBytes, bv.byteStride ?? compBytes)
        let baseOffset = (bv.byteOffset ?? 0) + (accessor.byteOffset ?? 0)
        guard baseOffset >= 0, accessor.count > 0 else { return [] }
        let lastByte = baseOffset + (accessor.count - 1) * stride + compBytes
        guard lastByte <= bin.count else { return [] }

        var out = [UInt32](repeating: 0, count: accessor.count)
        for i in 0..<accessor.count {
            let off = baseOffset + i * stride
            switch accessor.componentType {
            case 5121: out[i] = UInt32(bin[off])
            case 5123: out[i] = UInt32(readUInt16LE(bin, at: off))
            case 5125: out[i] = readUInt32LE(bin, at: off)
            default: out[i] = 0
            }
        }
        return out
    }

    private static func computeSmoothNormals(positions: [Float], indices: [UInt32]) -> [Float] {
        var normals = [Float](repeating: 0, count: positions.count)
        let vCount = positions.count / 3
        let triCount = indices.count / 3
        for t in 0..<triCount {
            let i0 = Int(indices[t * 3])
            let i1 = Int(indices[t * 3 + 1])
            let i2 = Int(indices[t * 3 + 2])
            guard i0 < vCount, i1 < vCount, i2 < vCount else { continue }
            let ax = positions[i0 * 3], ay = positions[i0 * 3 + 1], az = positions[i0 * 3 + 2]
            let bx = positions[i1 * 3], by = positions[i1 * 3 + 1], bz = positions[i1 * 3 + 2]
            let cx = positions[i2 * 3], cy = positions[i2 * 3 + 1], cz = positions[i2 * 3 + 2]
            let e1x = bx - ax, e1y = by - ay, e1z = bz - az
            let e2x = cx - ax, e2y = cy - ay, e2z = cz - az
            let nx = e1y * e2z - e1z * e2y
            let ny = e1z * e2x - e1x * e2z
            let nz = e1x * e2y - e1y * e2x
            for idx in [i0, i1, i2] {
                normals[idx * 3] += nx
                normals[idx * 3 + 1] += ny
                normals[idx * 3 + 2] += nz
            }
        }
        for i in 0..<vCount {
            let nx = normals[i * 3], ny = normals[i * 3 + 1], nz = normals[i * 3 + 2]
            let len = sqrt(nx * nx + ny * ny + nz * nz)
            if len > 1e-6 {
                normals[i * 3] = nx / len
                normals[i * 3 + 1] = ny / len
                normals[i * 3 + 2] = nz / len
            } else {
                normals[i * 3 + 1] = 1.0
            }
        }
        return normals
    }
}

// MARK: - Top-Down Orthographic Map Puck Snapshot Renderer

@MainActor
public enum SHVehicleTopDownPuckRenderer {
    /// Renders a crisp transparent Retina top-down snapshot (`168x168` px @3x = `56x56` pt) of the 3D vehicle
    /// facing straight UP (`0 deg` North on MapLibre), with a subtle ground drop-shadow for contrast on any map!
    public static func renderTopDownPuck(from sourceScene: SCNScene, yawOffsetDeg: Int) -> UIImage {
        let renderScene = SCNScene()
        renderScene.background.contents = UIColor.clear

        if let origRoot = sourceScene.rootNode.childNode(withName: SHVehicleGLBLoader.vehicleContainerNodeName, recursively: false) {
            let clone = origRoot.clone()
            let yawRad = Float(yawOffsetDeg) * Float.pi / 180.0
            clone.eulerAngles = SCNVector3(0, yawRad, 0)
            renderScene.rootNode.addChildNode(clone)
        }
        SHVehicleGLBLoader.installStudioLighting(in: renderScene)

        let camNode = SCNNode()
        let cam = SCNCamera()
        cam.usesOrthographicProjection = true
        cam.orthographicScale = 1.42
        cam.zNear = 0.1
        cam.zFar = 25.0
        camNode.camera = cam
        camNode.position = SCNVector3(0, 8.0, 0)
        camNode.eulerAngles = SCNVector3(-Float.pi * 0.5, 0, 0)
        renderScene.rootNode.addChildNode(camNode)

        let pixelSize = CGSize(width: 168, height: 168)
        let renderer = SCNRenderer(device: MTLCreateSystemDefaultDevice(), options: nil)
        renderer.scene = renderScene
        renderer.pointOfView = camNode
        renderer.autoenablesDefaultLighting = false

        let rawSnapshot = renderer.snapshot(atTime: 0, with: pixelSize, antialiasingMode: .multisampling4X)

        // Composite a subtle contact drop-shadow behind the top-down vehicle silhouette
        let format = UIGraphicsImageRendererFormat()
        format.scale = 3.0
        format.opaque = false
        let ptSize = CGSize(width: 56, height: 56)
        let imgRenderer = UIGraphicsImageRenderer(size: ptSize, format: format)
        return imgRenderer.image { ctx in
            let cg = ctx.cgContext
            cg.setShadow(offset: CGSize(width: 0, height: 1.5), blur: 3.5, color: UIColor.black.withAlphaComponent(0.45).cgColor)
            rawSnapshot.draw(in: CGRect(origin: .zero, size: ptSize))
        }
    }
}

// MARK: - Interactive SceneKit Vehicle Preview View (Horizontal-Only Turntable vs Full-Screen 360° Free Orbit/Zoom/Pan)

public struct SHVehicle3DPreviewView: UIViewRepresentable {
    public enum InteractionStyle: Equatable, Sendable {
        /// Horizontal-only left/right turntable spin (preserves vertical List scrolling, disables zoom/pan/pitch).
        case horizontalOnly
        /// Full-screen 360° free orbit + pinch zoom + two-finger pan.
        case fullFree3D
    }

    public let scene: SCNScene
    public let yawOffsetDeg: Int
    public let isDark: Bool
    public let interactionStyle: InteractionStyle
    public let cameraResetToken: Int

    public init(
        scene: SCNScene,
        yawOffsetDeg: Int,
        isDark: Bool,
        interactionStyle: InteractionStyle = .horizontalOnly,
        cameraResetToken: Int = 0
    ) {
        self.scene = scene
        self.yawOffsetDeg = yawOffsetDeg
        self.isDark = isDark
        self.interactionStyle = interactionStyle
        self.cameraResetToken = cameraResetToken
    }

    public func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    public func makeUIView(context: Context) -> SCNView {
        let scnView = SCNView(frame: .zero)
        scnView.scene = scene
        scnView.backgroundColor = isDark
            ? UIColor(red: 0.06, green: 0.09, blue: 0.15, alpha: 1.0)
            : UIColor(red: 0.91, green: 0.94, blue: 0.97, alpha: 1.0)
        scnView.antialiasingMode = .multisampling4X
        scnView.autoenablesDefaultLighting = false

        configureSceneRig(on: scnView, scene: scene)
        applyInteractionStyle(on: scnView, coordinator: context.coordinator)
        context.coordinator.baseYawOffsetDeg = yawOffsetDeg
        context.coordinator.lastCameraResetToken = cameraResetToken
        context.coordinator.applyCombinedYaw(to: scene)
        return scnView
    }

    public func updateUIView(_ scnView: SCNView, context: Context) {
        let sceneChanged = (scnView.scene !== scene)
        if sceneChanged {
            scnView.scene = scene
            context.coordinator.userSpinYawRad = 0
            configureSceneRig(on: scnView, scene: scene)
        }
        scnView.backgroundColor = isDark
            ? UIColor(red: 0.06, green: 0.09, blue: 0.15, alpha: 1.0)
            : UIColor(red: 0.91, green: 0.94, blue: 0.97, alpha: 1.0)
        updatePedestalTheme(in: scene)
        applyInteractionStyle(on: scnView, coordinator: context.coordinator)

        if context.coordinator.lastCameraResetToken != cameraResetToken {
            context.coordinator.lastCameraResetToken = cameraResetToken
            context.coordinator.userSpinYawRad = 0
            resetStudioCamera(on: scnView, scene: scene)
        }
        context.coordinator.baseYawOffsetDeg = yawOffsetDeg
        context.coordinator.applyCombinedYaw(to: scene)
    }

    public static func dismantleUIView(_ uiView: SCNView, coordinator: Coordinator) {
        coordinator.stopIdleSpin()
    }

    private func applyInteractionStyle(on scnView: SCNView, coordinator: Coordinator) {
        coordinator.scnView = scnView
        switch interactionStyle {
        case .horizontalOnly:
            scnView.allowsCameraControl = false
            if coordinator.horizontalPan == nil {
                let pan = UIPanGestureRecognizer(target: coordinator, action: #selector(Coordinator.handleHorizontalPan(_:)))
                pan.maximumNumberOfTouches = 1
                pan.delegate = coordinator
                scnView.addGestureRecognizer(pan)
                coordinator.horizontalPan = pan
            }
            if coordinator.doubleTapReset == nil {
                let dbl = UITapGestureRecognizer(target: coordinator, action: #selector(Coordinator.handleDoubleTapReset(_:)))
                dbl.numberOfTapsRequired = 2
                scnView.addGestureRecognizer(dbl)
                coordinator.doubleTapReset = dbl
            }
            coordinator.horizontalPan?.isEnabled = true
            coordinator.doubleTapReset?.isEnabled = true
            coordinator.startIdleSpinIfNeeded()
        case .fullFree3D:
            coordinator.stopIdleSpin()
            coordinator.horizontalPan?.isEnabled = false
            coordinator.doubleTapReset?.isEnabled = false
            scnView.allowsCameraControl = true
            scnView.defaultCameraController.interactionMode = .orbitTurntable
            scnView.defaultCameraController.inertiaEnabled = true
            scnView.defaultCameraController.minimumVerticalAngle = -88
            scnView.defaultCameraController.maximumVerticalAngle = 88
        }
    }

    private func resetStudioCamera(on scnView: SCNView, scene: SCNScene) {
        if let camNode = scene.rootNode.childNode(withName: "ShioriStudioCamera", recursively: false) {
            camNode.removeFromParentNode()
        }
        if let tgtNode = scene.rootNode.childNode(withName: "ShioriStudioCameraTarget", recursively: false) {
            tgtNode.removeFromParentNode()
        }
        configureSceneRig(on: scnView, scene: scene)
        if interactionStyle == .fullFree3D {
            let midY = computeCameraTargetY(in: scene)
            scnView.defaultCameraController.target = SCNVector3(0, midY, 0)
        }
    }

    private func computeCameraTargetY(in scene: SCNScene) -> Float {
        guard let pivot = scene.rootNode.childNode(withName: SHVehicleGLBLoader.vehicleContainerNodeName, recursively: false) else {
            return 0.55
        }
        let (bMin, bMax) = SHVehicleGLBLoader.computeExactWorldBounds(of: pivot)
        let h = max(0.3, bMax.y - bMin.y)
        // Aim squarely at the vehicle's vertical center (shifted slightly up so top HUD labels never clip the roof/windshield)
        return bMin.y + h * 0.54
    }

    private func updatePedestalTheme(in scene: SCNScene) {
        if let discMat = scene.rootNode.childNode(withName: "ShioriStudioPedestal", recursively: false)?.geometry?.firstMaterial {
            discMat.diffuse.contents = isDark
                ? UIColor(red: 0.11, green: 0.15, blue: 0.23, alpha: 0.92)
                : UIColor(red: 0.84, green: 0.88, blue: 0.93, alpha: 0.95)
        }
        if let ringMat = scene.rootNode.childNode(withName: "ShioriStudioPedestalRing", recursively: false)?.geometry?.firstMaterial {
            let rimColor = isDark
                ? UIColor(red: 0.28, green: 0.72, blue: 0.98, alpha: 0.72)
                : UIColor(red: 0.18, green: 0.48, blue: 0.85, alpha: 0.55)
            ringMat.diffuse.contents = rimColor
            ringMat.emission.contents = rimColor
        }
    }

    private static func makeRadialContactShadowTexture() -> UIImage {
        let sz = CGSize(width: 128, height: 128)
        let renderer = UIGraphicsImageRenderer(size: sz)
        return renderer.image { ctx in
            let cg = ctx.cgContext
            let colors = [
                UIColor.black.withAlphaComponent(0.55).cgColor,
                UIColor.black.withAlphaComponent(0.24).cgColor,
                UIColor.black.withAlphaComponent(0.0).cgColor
            ] as CFArray
            let locs: [CGFloat] = [0.0, 0.46, 1.0]
            if let grad = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: locs) {
                let center = CGPoint(x: sz.width * 0.5, y: sz.height * 0.5)
                cg.drawRadialGradient(grad, startCenter: center, startRadius: 2, endCenter: center, endRadius: sz.width * 0.5, options: [])
            }
        }
    }

    private func configureSceneRig(on scnView: SCNView, scene: SCNScene) {
        // Sleek showroom turntable disc + glowing accent ring + soft contact shadow beneath tires
        if scene.rootNode.childNode(withName: "ShioriStudioPedestal", recursively: false) == nil {
            let disc = SCNCylinder(radius: 1.72, height: 0.032)
            disc.radialSegmentCount = 64
            let mat = SCNMaterial()
            mat.lightingModel = .physicallyBased
            mat.diffuse.contents = isDark
                ? UIColor(red: 0.11, green: 0.15, blue: 0.23, alpha: 0.92)
                : UIColor(red: 0.84, green: 0.88, blue: 0.93, alpha: 0.95)
            mat.metalness.contents = NSNumber(value: 0.35)
            mat.roughness.contents = NSNumber(value: 0.42)
            disc.materials = [mat]
            let discNode = SCNNode(geometry: disc)
            discNode.name = "ShioriStudioPedestal"
            discNode.position = SCNVector3(0, -0.02, 0)
            scene.rootNode.addChildNode(discNode)

            let ring = SCNTorus(ringRadius: 1.72, pipeRadius: 0.012)
            ring.ringSegmentCount = 64
            let ringMat = SCNMaterial()
            ringMat.lightingModel = .constant
            let rimColor = isDark
                ? UIColor(red: 0.28, green: 0.72, blue: 0.98, alpha: 0.72)
                : UIColor(red: 0.18, green: 0.48, blue: 0.85, alpha: 0.55)
            ringMat.diffuse.contents = rimColor
            ringMat.emission.contents = rimColor
            ring.materials = [ringMat]
            let ringNode = SCNNode(geometry: ring)
            ringNode.name = "ShioriStudioPedestalRing"
            ringNode.position = SCNVector3(0, -0.004, 0)
            scene.rootNode.addChildNode(ringNode)

            let shadowPlane = SCNPlane(width: 2.6, height: 2.6)
            let shadowMat = SCNMaterial()
            shadowMat.lightingModel = .constant
            shadowMat.diffuse.contents = Self.makeRadialContactShadowTexture()
            shadowMat.isDoubleSided = false
            shadowMat.writesToDepthBuffer = false
            shadowPlane.materials = [shadowMat]
            let shadowNode = SCNNode(geometry: shadowPlane)
            shadowNode.name = "ShioriStudioContactShadow"
            shadowNode.eulerAngles = SCNVector3(-Float.pi * 0.5, 0, 0)
            shadowNode.position = SCNVector3(0, 0.002, 0)
            scene.rootNode.addChildNode(shadowNode)
        }

        // Studio 3/4 hero camera dynamically framed to the vehicle's true vertical center so the ENTIRE
        // vehicle (mirrors, windshield, wheels, and pedestal) sits comfortably inside the viewport with margins!
        let targetY = computeCameraTargetY(in: scene)
        let targetNode: SCNNode
        if let existingTarget = scene.rootNode.childNode(withName: "ShioriStudioCameraTarget", recursively: false) {
            existingTarget.position = SCNVector3(0, targetY, 0)
            targetNode = existingTarget
        } else {
            let t = SCNNode()
            t.name = "ShioriStudioCameraTarget"
            t.position = SCNVector3(0, targetY, 0)
            scene.rootNode.addChildNode(t)
            targetNode = t
        }

        if let existingCam = scene.rootNode.childNode(withName: "ShioriStudioCamera", recursively: false) {
            scnView.pointOfView = existingCam
        } else {
            let camNode = SCNNode()
            camNode.name = "ShioriStudioCamera"
            let cam = SCNCamera()
            cam.fieldOfView = 38
            cam.zNear = 0.05
            cam.zFar = 100
            camNode.camera = cam
            // Pulled back cleanly so both long cars and tall motorcycles fit 100% inside the card & fullscreen view
            camNode.position = SCNVector3(3.40, targetY + 1.12, 3.70)
            let look = SCNLookAtConstraint(target: targetNode)
            look.isGimbalLockEnabled = true
            camNode.constraints = [look]
            scene.rootNode.addChildNode(camNode)
            scnView.pointOfView = camNode
        }
        if interactionStyle == .fullFree3D {
            scnView.defaultCameraController.target = SCNVector3(0, targetY, 0)
        }
    }

    @MainActor
    public final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        weak var scnView: SCNView?
        var horizontalPan: UIPanGestureRecognizer?
        var doubleTapReset: UITapGestureRecognizer?
        var baseYawOffsetDeg: Int = 0
        var userSpinYawRad: Float = 0
        var lastCameraResetToken: Int = 0
        private var panStartYawRad: Float = 0
        private var idleDisplayLink: CADisplayLink?
        private var lastTickTime: CFTimeInterval = 0
        private var idlePausedUntil: CFTimeInterval = 0
        private var isDragging: Bool = false

        func applyCombinedYaw(to scene: SCNScene?) {
            guard let root = scene?.rootNode.childNode(withName: SHVehicleGLBLoader.vehicleContainerNodeName, recursively: false) else { return }
            let baseRad = Float(baseYawOffsetDeg) * Float.pi / 180.0
            root.eulerAngles = SCNVector3(0, baseRad + userSpinYawRad, 0)
        }

        func startIdleSpinIfNeeded() {
            guard idleDisplayLink == nil else { return }
            let link = CADisplayLink(target: self, selector: #selector(handleIdleSpinTick(_:)))
            link.preferredFrameRateRange = CAFrameRateRange(minimum: 24, maximum: 60, preferred: 30)
            link.add(to: .main, forMode: .common)
            idleDisplayLink = link
            lastTickTime = CACurrentMediaTime()
        }

        func stopIdleSpin() {
            idleDisplayLink?.invalidate()
            idleDisplayLink = nil
        }

        @objc private func handleIdleSpinTick(_ link: CADisplayLink) {
            let now = CACurrentMediaTime()
            let dt = (lastTickTime > 0) ? min(0.05, max(0.004, now - lastTickTime)) : 0.033
            lastTickTime = now
            guard !isDragging, now >= idlePausedUntil, let scene = scnView?.scene else { return }
            // Gentle showroom turntable drift (~10°/sec)
            userSpinYawRad += Float(dt) * 0.175
            if userSpinYawRad > Float.pi * 2 { userSpinYawRad -= Float.pi * 2 }
            applyCombinedYaw(to: scene)
        }

        public func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard let pan = gestureRecognizer as? UIPanGestureRecognizer, let view = pan.view else { return true }
            let vel = pan.velocity(in: view)
            // Only claim predominantly horizontal swipes so vertical List scrolling works effortlessly!
            return Swift.abs(vel.x) >= Swift.abs(vel.y) * 1.1
        }

        @objc func handleDoubleTapReset(_ tap: UITapGestureRecognizer) {
            idlePausedUntil = CACurrentMediaTime() + 2.5
            userSpinYawRad = 0
            SCNTransaction.begin()
            SCNTransaction.animationDuration = 0.36
            SCNTransaction.animationTimingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            applyCombinedYaw(to: scnView?.scene)
            SCNTransaction.commit()
        }

        @objc func handleHorizontalPan(_ pan: UIPanGestureRecognizer) {
            guard let view = pan.view else { return }
            switch pan.state {
            case .began:
                isDragging = true
                panStartYawRad = userSpinYawRad
            case .changed:
                let tx = pan.translation(in: view).x
                userSpinYawRad = panStartYawRad + Float(tx) * 0.012
                applyCombinedYaw(to: scnView?.scene)
            case .ended, .cancelled:
                isDragging = false
                idlePausedUntil = CACurrentMediaTime() + 3.2
                let vx = pan.velocity(in: view).x
                let inertiaRad = max(-1.35, min(1.35, Float(vx) * 0.00050))
                userSpinYawRad += inertiaRad
                SCNTransaction.begin()
                SCNTransaction.animationDuration = 0.34
                SCNTransaction.animationTimingFunction = CAMediaTimingFunction(name: .easeOut)
                applyCombinedYaw(to: scnView?.scene)
                SCNTransaction.commit()
            default:
                break
            }
        }
    }
}
#endif
