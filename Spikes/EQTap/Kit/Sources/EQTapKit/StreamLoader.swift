import AVFoundation
import Foundation

/// Прогрессивный HTTP без сети: схема spike-stream://, куски по 64 КБ с задержкой 20 мс.
public final class StreamLoader: NSObject, AVAssetResourceLoaderDelegate, @unchecked Sendable {
    let data: Data
    let queue = DispatchQueue(label: "eqtap.stream-loader")

    public init(data: Data) {
        self.data = data
    }

    public func makeAsset() -> AVURLAsset {
        let asset = AVURLAsset(url: URL(string: "spike-stream://fixture/aac-10s.m4a")!)
        asset.resourceLoader.setDelegate(self, queue: queue)
        return asset
    }

    public func resourceLoader(_ resourceLoader: AVAssetResourceLoader,
                               shouldWaitForLoadingOfRequestedResource loadingRequest: AVAssetResourceLoadingRequest) -> Bool {
        if let info = loadingRequest.contentInformationRequest {
            info.contentType = AVFileType.m4a.rawValue
            info.contentLength = Int64(data.count)
            info.isByteRangeAccessSupported = true
        }
        guard let dataRequest = loadingRequest.dataRequest else {
            loadingRequest.finishLoading()
            return true
        }
        let start = Int(dataRequest.requestedOffset)
        let end = dataRequest.requestsAllDataToEndOfResource
            ? data.count : min(data.count, start + dataRequest.requestedLength)
        send(loadingRequest, from: start, to: end)
        return true
    }

    private func send(_ request: AVAssetResourceLoadingRequest, from offset: Int, to end: Int) {
        nonisolated(unsafe) let request = request
        guard !request.isCancelled else { return }
        guard offset < end else {
            request.finishLoading()
            return
        }
        let next = min(end, offset + 65_536)
        request.dataRequest?.respond(with: data.subdata(in: offset..<next))
        queue.asyncAfter(deadline: .now() + .milliseconds(20)) { [self] in
            send(request, from: next, to: end)
        }
    }
}
