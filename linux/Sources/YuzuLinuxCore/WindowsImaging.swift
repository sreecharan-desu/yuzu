import Foundation
#if os(Windows)
import WinSDK

/// Still-image conversion with Windows Imaging Component.
/// Stock Windows can read and write JPEG, PNG, BMP, GIF and TIFF. WebP and HEIC
/// depend on codecs that may be missing, so each format is probed before it is offered.
enum WindowsImaging {
    private static let lock = NSLock()
    private static var decodeOK: [String: Bool] = [:]
    private static var encodeOK: [String: Bool] = [:]

    static let readable: Set<String> = ["jpg", "jpeg", "png", "bmp", "gif", "tif", "tiff", "webp", "heic", "heif"]
    static let writable: Set<Target> = [.jpg, .png, .bmp, .gif, .tiff, .webp]

    static func canConvert(_ src: URL, to t: Target) -> Bool {
        let ext = src.pathExtension.lowercased()
        guard readable.contains(ext), writable.contains(t) else { return false }
        return canDecode(ext) && canEncode(t)
    }

    static func convert(_ src: URL, to t: Target, dest: URL) throws {
        try withFactory { factory in
            var decoder: UnsafeMutablePointer<IWICBitmapDecoder>?
            let decodeHR = src.path.withWindowsWide { path in
                factory.pointee.lpVtbl.pointee.CreateDecoderFromFilename(
                    factory, path, nil, DWORD(GENERIC_READ), WICDecodeMetadataCacheOnDemand, &decoder
                )
            }
            guard decodeHR >= 0, let decoder else {
                throw PlanError.failed("Windows could not read \(src.lastPathComponent)")
            }
            defer { _ = decoder.pointee.lpVtbl.pointee.Release(decoder) }

            var frame: UnsafeMutablePointer<IWICBitmapFrameDecode>?
            guard decoder.pointee.lpVtbl.pointee.GetFrame(decoder, 0, &frame) >= 0, let frame else {
                throw PlanError.failed("Windows could not read a frame from \(src.lastPathComponent)")
            }
            defer { _ = frame.pointee.lpVtbl.pointee.Release(frame) }

            let frameSource = UnsafeMutableRawPointer(frame).assumingMemoryBound(to: IWICBitmapSource.self)
            var bgra = GUID_WICPixelFormat32bppBGRA
            let decoded = try formatConverter(factory, source: frameSource, format: &bgra, palette: nil)
            defer { _ = decoded.pointee.lpVtbl.pointee.Release(decoded) }

            // JPEG and BMP have no alpha. Flatten onto white so transparent pixels stay light.
            let flat: UnsafeMutablePointer<IWICBitmap>?
            if t == .jpg || t == .bmp {
                flat = try flattenOnWhite(factory, source: decoded)
            } else {
                flat = nil
            }
            defer { if let flat { _ = flat.pointee.lpVtbl.pointee.Release(flat) } }

            let prepared: UnsafeMutablePointer<IWICBitmapSource>
            if let flat {
                prepared = UnsafeMutableRawPointer(flat).assumingMemoryBound(to: IWICBitmapSource.self)
            } else {
                prepared = UnsafeMutableRawPointer(decoded).assumingMemoryBound(to: IWICBitmapSource.self)
            }

            var palette: UnsafeMutablePointer<IWICPalette>?
            if t == .gif {
                guard factory.pointee.lpVtbl.pointee.CreatePalette(factory, &palette) >= 0, let created = palette else {
                    throw PlanError.failed("Windows could not build a GIF palette")
                }
                let surface = prepared
                guard created.pointee.lpVtbl.pointee.InitializeFromBitmap(created, surface, 256, true) >= 0 else {
                    _ = created.pointee.lpVtbl.pointee.Release(created)
                    throw PlanError.failed("Windows could not build a GIF palette")
                }
            }
            defer { if let palette { _ = palette.pointee.lpVtbl.pointee.Release(palette) } }

            var pixelFormat = pixelFormat(for: t)
            let encodedSource = try formatConverter(factory, source: prepared, format: &pixelFormat, palette: palette)
            defer { _ = encodedSource.pointee.lpVtbl.pointee.Release(encodedSource) }

            try write(factory, source: encodedSource, palette: palette, pixelFormat: &pixelFormat, target: t, dest: dest)
        }
    }

    private static func canDecode(_ ext: String) -> Bool {
        lock.lock()
        if let hit = decodeOK[ext] { lock.unlock(); return hit }
        lock.unlock()
        let ok = probe(container(forExtension: ext), encode: false)
        lock.lock(); decodeOK[ext] = ok; lock.unlock()
        return ok
    }

    private static func canEncode(_ t: Target) -> Bool {
        let key = t.rawValue
        lock.lock()
        if let hit = encodeOK[key] { lock.unlock(); return hit }
        lock.unlock()
        let ok = probe(containerFormat(for: t), encode: true)
        lock.lock(); encodeOK[key] = ok; lock.unlock()
        return ok
    }

    private static func probe(_ container: GUID, encode: Bool) -> Bool {
        var available = false
        do {
            try withFactory { factory in
                var format = container
                if encode {
                    var encoder: UnsafeMutablePointer<IWICBitmapEncoder>?
                    let hr = factory.pointee.lpVtbl.pointee.CreateEncoder(factory, &format, nil, &encoder)
                    if hr >= 0, let encoder {
                        available = true
                        _ = encoder.pointee.lpVtbl.pointee.Release(encoder)
                    }
                } else {
                    var decoder: UnsafeMutablePointer<IWICBitmapDecoder>?
                    let hr = factory.pointee.lpVtbl.pointee.CreateDecoder(factory, &format, nil, &decoder)
                    if hr >= 0, let decoder {
                        available = true
                        _ = decoder.pointee.lpVtbl.pointee.Release(decoder)
                    }
                }
            }
        } catch {
            available = false
        }
        return available
    }

    private static func withFactory(_ body: (UnsafeMutablePointer<IWICImagingFactory>) throws -> Void) throws {
        let coinit = DWORD(COINIT_MULTITHREADED.rawValue)
        let hrInit = CoInitializeEx(nil, coinit)
        let shouldUninit = hrInit == S_OK || hrInit == S_FALSE
        defer { if shouldUninit { CoUninitialize() } }

        var clsid = CLSID_WICImagingFactory
        var iid = IID_IWICImagingFactory
        var factoryRaw: LPVOID?
        let factoryHR = CoCreateInstance(&clsid, nil, DWORD(CLSCTX_INPROC_SERVER.rawValue), &iid, &factoryRaw)
        guard factoryHR >= 0, let factoryRaw else { throw PlanError.failed("Windows imaging is unavailable") }
        let factory = factoryRaw.assumingMemoryBound(to: IWICImagingFactory.self)
        defer { _ = factory.pointee.lpVtbl.pointee.Release(factory) }
        try body(factory)
    }

    private static func formatConverter(
        _ factory: UnsafeMutablePointer<IWICImagingFactory>,
        source: UnsafeMutablePointer<IWICBitmapSource>,
        format: inout WICPixelFormatGUID,
        palette: UnsafeMutablePointer<IWICPalette>?
    ) throws -> UnsafeMutablePointer<IWICFormatConverter> {
        var converter: UnsafeMutablePointer<IWICFormatConverter>?
        guard factory.pointee.lpVtbl.pointee.CreateFormatConverter(factory, &converter) >= 0, let converter else {
            throw PlanError.failed("Windows could not prepare the image converter")
        }
        let paletteType = palette == nil ? WICBitmapPaletteTypeCustom : WICBitmapPaletteTypeCustom
        let initHR = converter.pointee.lpVtbl.pointee.Initialize(
            converter, source, &format, WICBitmapDitherTypeNone, palette, 0, paletteType
        )
        guard initHR >= 0 else {
            _ = converter.pointee.lpVtbl.pointee.Release(converter)
            throw PlanError.failed("Windows could not convert the image pixels")
        }
        return converter
    }

    private static func flattenOnWhite(
        _ factory: UnsafeMutablePointer<IWICImagingFactory>,
        source: UnsafeMutablePointer<IWICFormatConverter>
    ) throws -> UnsafeMutablePointer<IWICBitmap> {
        let bitmapSource = UnsafeMutableRawPointer(source).assumingMemoryBound(to: IWICBitmapSource.self)
        var bitmap: UnsafeMutablePointer<IWICBitmap>?
        guard factory.pointee.lpVtbl.pointee.CreateBitmapFromSource(factory, bitmapSource, WICBitmapCacheOnLoad, &bitmap) >= 0,
              let bitmap else {
            throw PlanError.failed("Windows could not prepare the image")
        }
        var width: UINT = 0, height: UINT = 0
        _ = bitmap.pointee.lpVtbl.pointee.GetSize(bitmap, &width, &height)
        var locked: UnsafeMutablePointer<IWICBitmapLock>?
        let lockHR = bitmap.pointee.lpVtbl.pointee.Lock(bitmap, nil, DWORD(WICBitmapLockWrite.rawValue), &locked)
        guard lockHR >= 0, let locked else {
            _ = bitmap.pointee.lpVtbl.pointee.Release(bitmap)
            throw PlanError.failed("Windows could not prepare the image")
        }
        defer { _ = locked.pointee.lpVtbl.pointee.Release(locked) }

        var stride: UINT = 0
        var byteCount: UINT = 0
        var pixels: UnsafeMutablePointer<BYTE>?
        guard locked.pointee.lpVtbl.pointee.GetStride(locked, &stride) >= 0,
              locked.pointee.lpVtbl.pointee.GetDataPointer(locked, &byteCount, &pixels) >= 0,
              let pixels else {
            _ = bitmap.pointee.lpVtbl.pointee.Release(bitmap)
            throw PlanError.failed("Windows could not prepare the image")
        }
        for y in 0..<Int(height) {
            let row = pixels.advanced(by: y * Int(stride))
            for x in 0..<Int(width) {
                let p = row.advanced(by: x * 4)
                let alpha = Int(p[3])
                if alpha < 255 {
                    for c in 0..<3 {
                        let src = Int(p[c])
                        p[c] = BYTE((src * alpha + 255 * (255 - alpha) + 127) / 255)
                    }
                    p[3] = 255
                }
            }
        }
        return bitmap
    }

    private static func write(
        _ factory: UnsafeMutablePointer<IWICImagingFactory>,
        source: UnsafeMutablePointer<IWICFormatConverter>,
        palette: UnsafeMutablePointer<IWICPalette>?,
        pixelFormat: inout WICPixelFormatGUID,
        target: Target,
        dest: URL
    ) throws {
        var container = containerFormat(for: target)
        var encoder: UnsafeMutablePointer<IWICBitmapEncoder>?
        guard factory.pointee.lpVtbl.pointee.CreateEncoder(factory, &container, nil, &encoder) >= 0, let encoder else {
            throw PlanError.failed("Windows cannot write \(target.cliName)")
        }
        defer { _ = encoder.pointee.lpVtbl.pointee.Release(encoder) }

        var stream: UnsafeMutablePointer<IWICStream>?
        guard factory.pointee.lpVtbl.pointee.CreateStream(factory, &stream) >= 0, let stream else {
            throw PlanError.failed("Windows could not create the output file")
        }
        defer { _ = stream.pointee.lpVtbl.pointee.Release(stream) }

        let streamHR = dest.path.withWindowsWide { path in
            stream.pointee.lpVtbl.pointee.InitializeFromFilename(stream, path, DWORD(GENERIC_WRITE))
        }
        guard streamHR >= 0 else { throw PlanError.failed("could not write \(dest.lastPathComponent)") }
        let output = UnsafeMutableRawPointer(stream).assumingMemoryBound(to: IStream.self)
        guard encoder.pointee.lpVtbl.pointee.Initialize(encoder, output, WICBitmapEncoderNoCache) >= 0 else {
            throw PlanError.failed("Windows could not start the \(target.cliName) encoder")
        }

        var encoded: UnsafeMutablePointer<IWICBitmapFrameEncode>?
        var options: UnsafeMutablePointer<IPropertyBag2>?
        guard encoder.pointee.lpVtbl.pointee.CreateNewFrame(encoder, &encoded, &options) >= 0, let encoded else {
            throw PlanError.failed("Windows could not create the output frame")
        }
        defer {
            _ = encoded.pointee.lpVtbl.pointee.Release(encoded)
            if let options { _ = options.pointee.lpVtbl.pointee.Release(options) }
        }
        guard encoded.pointee.lpVtbl.pointee.Initialize(encoded, options) >= 0 else {
            throw PlanError.failed("Windows could not initialize the output frame")
        }
        var width: UINT = 0, height: UINT = 0
        let sourceBits = UnsafeMutableRawPointer(source).assumingMemoryBound(to: IWICBitmapSource.self)
        _ = source.pointee.lpVtbl.pointee.GetSize(source, &width, &height)
        _ = encoded.pointee.lpVtbl.pointee.SetSize(encoded, width, height)
        var writtenFormat = pixelFormat
        _ = encoded.pointee.lpVtbl.pointee.SetPixelFormat(encoded, &writtenFormat)
        if let palette {
            _ = encoded.pointee.lpVtbl.pointee.SetPalette(encoded, palette)
        }
        guard encoded.pointee.lpVtbl.pointee.WriteSource(encoded, sourceBits, nil) >= 0 else {
            throw PlanError.failed("Windows could not write \(dest.lastPathComponent)")
        }
        guard encoded.pointee.lpVtbl.pointee.Commit(encoded) >= 0, encoder.pointee.lpVtbl.pointee.Commit(encoder) >= 0 else {
            throw PlanError.failed("Windows could not finish \(dest.lastPathComponent)")
        }
    }

    private static func container(forExtension ext: String) -> GUID {
        switch ext {
        case "jpg", "jpeg": return GUID_ContainerFormatJpeg
        case "png": return GUID_ContainerFormatPng
        case "bmp": return GUID_ContainerFormatBmp
        case "gif": return GUID_ContainerFormatGif
        case "tif", "tiff": return GUID_ContainerFormatTiff
        case "webp": return GUID_ContainerFormatWebp
        case "heic", "heif": return GUID_ContainerFormatHeif
        default: return GUID_ContainerFormatPng
        }
    }

    private static func containerFormat(for t: Target) -> GUID {
        switch t {
        case .jpg: return GUID_ContainerFormatJpeg
        case .png: return GUID_ContainerFormatPng
        case .bmp: return GUID_ContainerFormatBmp
        case .gif: return GUID_ContainerFormatGif
        case .tiff: return GUID_ContainerFormatTiff
        case .webp: return GUID_ContainerFormatWebp
        default: return GUID_ContainerFormatPng
        }
    }

    private static func pixelFormat(for t: Target) -> WICPixelFormatGUID {
        switch t {
        case .jpg, .bmp: return GUID_WICPixelFormat24bppBGR
        case .gif: return GUID_WICPixelFormat8bppIndexed
        default: return GUID_WICPixelFormat32bppBGRA
        }
    }
}
#endif
