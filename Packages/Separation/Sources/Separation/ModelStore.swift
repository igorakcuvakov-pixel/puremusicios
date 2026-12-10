import CoreML
import Foundation

/// Модель разделения — часть приложения: `htdemucs.mlpackage` лежит в таргете, Xcode компилирует её в
/// `htdemucs.mlmodelc` в бандле. Ни загрузки, ни импорта нет: модели нет в бандле — это ошибка сборки
/// («Модель разделения не найдена в приложении»).
public struct ModelStore: Sendable {
    /// Имя ресурса в бандле: `htdemucs.mlmodelc`.
    public static let resourceName = "htdemucs"
    /// Официальный чекпоинт Meta, из которого сделана своя конвертация (`Tools/convert-htdemucs`).
    public static let checkpointSHA256 = "8726e21a993978c7ba086d3872e7608d7d5bfca646ca4aca459ffda844faa8b4"
    public static let modelName = "htdemucs-v4"

    /// Контракт конвертации: STFT/ISTFT снаружи (vDSP), модель — только нейросеть.
    static let segment = ChunkPlan.htdemucsSegment            // 343 980 сэмплов = 7,8 с
    static let nfft = 4096
    static let hop = 1024
    static let bins = nfft / 2                                  // 2048
    static let frames = (segment + hop - 1) / hop               // 336
    static let inputs: [String: [Int]] = ["mix": [1, 2, segment], "spec": [1, 4, bins, frames]]
    static let outputs: [String: [Int]] = ["wave": [1, 4, 2, segment], "zout": [1, 16, bins, frames]]

    /// Скомпилированная модель (`.mlmodelc`) или nil, если её нет в бандле.
    public let modelURL: URL?

    /// Модель из бандла приложения.
    public init(bundle: Bundle = .main) {
        modelURL = bundle.url(forResource: Self.resourceName, withExtension: "mlmodelc")
    }

    /// Явный путь к `.mlmodelc` (тесты на Mac).
    public init(modelURL: URL?) {
        self.modelURL = modelURL
    }

    /// Модель есть в сборке.
    public var isInstalled: Bool {
        guard let modelURL else { return false }
        return FileManager.default.fileExists(atPath: modelURL.path(percentEncoded: false))
    }

    /// Размер модели на диске, байты (0, если её нет).
    public var sizeBytes: Int64 {
        guard let modelURL, isInstalled else { return 0 }
        return Self.directorySize(modelURL)
    }

    /// Загрузить и проверить контракт входов/выходов.
    func load(computeUnits: MLComputeUnits) async throws -> MLModel {
        guard let modelURL, isInstalled else { throw SeparationError.modelMissing }
        let configuration = MLModelConfiguration()
        configuration.computeUnits = computeUnits
        let model: MLModel
        do {
            model = try await MLModel.load(contentsOf: modelURL, configuration: configuration)
        } catch {
            throw SeparationError.modelLoadFailed(error.localizedDescription)
        }
        try Self.checkContract(model.modelDescription)
        return model
    }

    static func checkContract(_ description: MLModelDescription) throws {
        func shape(_ feature: MLFeatureDescription?) -> [Int]? {
            feature?.multiArrayConstraint?.shape.map(\.intValue)
        }
        for (name, expected) in inputs where shape(description.inputDescriptionsByName[name]) != expected {
            throw SeparationError.modelMismatch("вход «\(name)» не \(expected)")
        }
        for (name, expected) in outputs {
            guard let feature = description.outputDescriptionsByName[name], feature.type == .multiArray else {
                throw SeparationError.modelMismatch("нет выхода «\(name)»")
            }
            // Форма выхода в описании mlprogram бывает пустой — тогда её проверит первый прогон.
            if let got = shape(feature), !got.isEmpty, got != expected {
                throw SeparationError.modelMismatch("выход «\(name)» \(got), ждали \(expected)")
            }
        }
    }

    static func directorySize(_ url: URL) -> Int64 {
        let keys: [URLResourceKey] = [.totalFileAllocatedSizeKey, .fileAllocatedSizeKey, .isRegularFileKey]
        guard let walker = FileManager.default.enumerator(at: url, includingPropertiesForKeys: keys) else { return 0 }
        var total: Int64 = 0
        for case let file as URL in walker {
            guard let values = try? file.resourceValues(forKeys: Set(keys)), values.isRegularFile == true else { continue }
            total += Int64(values.totalFileAllocatedSize ?? values.fileAllocatedSize ?? 0)
        }
        return total
    }
}
