import Foundation
#if os(Windows)
import WinSDK

/// Still-image conversion with Windows Imaging Component. No ImageMagick install required
/// for the formats Windows ships: JPEG, PNG, BMP, GIF and TIFF.
enum WindowsImaging {
    static let readable: Set<String> = ["jpg", "jpeg", "png", "bmp", "gif", "tif", "tiff", "webp", "heic", "heif"]
    static let writable: Set<Target> = [.jpg, .png, .bmp, .gif, .tiff]

    static func canConvert(_ src: URL, to t: Target) -> Bool {
        readable.contains(src.pathExtension.lowercased()) && writable.contains(t)
    }

    static func convert(_ src: URL, to t: Target, dest: URL) throws {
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

        var converter: UnsafeMutablePointer<IWICFormatConverter>?
        guard factory.pointee.lpVtbl.pointee.CreateFormatConverter(factory, &converter) >= 0, let converter else {
            throw PlanError.failed("Windows could not prepare the image converter")
        }
        defer { _ = converter.pointee.lpVtbl.pointee.Release(converter) }

        var pixelFormat = pixelFormat(for: t)
        let source = UnsafeMutableRawPointer(frame).assumingMemoryBound(to: IWICBitmapSource.self)
        let initHR = converter.pointee.lpVtbl.pointee.Initialize(
            converter, source, &pixelFormat, WICBitmapDitherTypeNone, nil, 0, WICBitmapPaletteTypeCustom
        )
        guard initHR >= 0 else { throw PlanError.failed("Windows could not convert \(src.lastPathComponent)") }

        var container = containerFormat(for: t)
        var encoder: UnsafeMutablePointer<IWICBitmapEncoder>?
        guard factory.pointee.lpVtbl.pointee.CreateEncoder(factory, &container, nil, &encoder) >= 0, let encoder else {
            throw PlanError.failed("Windows cannot write \(t.cliName)")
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
            throw PlanError.failed("Windows could not start the \(t.cliName) encoder")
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
        _ = frame.pointee.lpVtbl.pointee.GetSize(frame, &width, &height)
        _ = encoded.pointee.lpVtbl.pointee.SetSize(encoded, width, height)
        var writtenFormat = pixelFormat
        _ = encoded.pointee.lpVtbl.pointee.SetPixelFormat(encoded, &writtenFormat)
        let converted = UnsafeMutableRawPointer(converter).assumingMemoryBound(to: IWICBitmapSource.self)
        guard encoded.pointee.lpVtbl.pointee.WriteSource(encoded, converted, nil) >= 0 else {
            throw PlanError.failed("Windows could not write \(dest.lastPathComponent)")
        }
        guard encoded.pointee.lpVtbl.pointee.Commit(encoded) >= 0, encoder.pointee.lpVtbl.pointee.Commit(encoder) >= 0 else {
            throw PlanError.failed("Windows could not finish \(dest.lastPathComponent)")
        }
    }

    private static func containerFormat(for t: Target) -> GUID {
        switch t {
        case .jpg: return GUID_ContainerFormatJpeg
        case .png: return GUID_ContainerFormatPng
        case .bmp: return GUID_ContainerFormatBmp
        case .gif: return GUID_ContainerFormatGif
        case .tiff: return GUID_ContainerFormatTiff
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
