import Foundation

// Read just the first bounded block(s) for migrated threads missing an originator.
// Never expand an entire archive or extract anything to disk.
func metadataPrefix(_ url: URL) -> Data? {
    let limit = 1024 * 1024
    if let file = try? FileHandle(forReadingFrom:url) {
        defer { try? file.close() }
        return try? file.read(upToCount:limit)
    }
    #if KAJO_ZSTD
    let archive = url.appendingPathExtension("zst")
    guard archive.resolvingSymlinksInPath().path == archive.path,
          let file = try? FileHandle(forReadingFrom:archive) else { return nil }
    defer { try? file.close() }
    guard let input = try? file.read(upToCount:limit), let stream = ZSTD_createDStream() else { return nil }
    defer { ZSTD_freeDStream(stream) }
    guard ZSTD_isError(ZSTD_DCtx_setParameter(stream,ZSTD_d_windowLogMax,26)) == 0 else { return nil }
    var data = Data(count:limit)
    let length = input.withUnsafeBytes { src in
        data.withUnsafeMutableBytes { dst -> Int in
            var source = ZSTD_inBuffer(src:src.baseAddress,size:src.count,pos:0)
            var target = ZSTD_outBuffer(dst:dst.baseAddress,size:dst.count,pos:0)
            let result = ZSTD_decompressStream(stream,&target,&source)
            return ZSTD_isError(result) == 0 ? target.pos : 0
        }
    }
    return data.prefix(length)
    #else
    return nil
    #endif
}
