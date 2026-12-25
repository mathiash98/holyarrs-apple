#if os(tvOS)
import CryptoKit
import ImageIO
import UIKit

/// The home screen shows only a picture until you swipe up, so the label, the title's logo (or name), the facts and a
/// short description are drawn into it, over the row of apps. The app draws: an extension may use only about 26 MB.
nonisolated enum Poster {
    /// Change it when the drawing changes.
    private static let version = "4"
    private static let size = CGSize(width: 1920, height: 1080) // small enough to hand twelve of them to the home screen

    /// The same for the same words and pictures, so each is drawn once.
    static func key(_ i: TopShelfList.Item) -> String {
        let all = [version, i.picture, i.logo, i.title, i.context, i.facts, i.summary].map { $0 ?? "" }.joined(separator: "\n")
        return SHA256.hash(data: Data(all.utf8)).prefix(12).map { String(format: "%02x", $0) }.joined()
    }

    @concurrent static func make(_ i: TopShelfList.Item) async -> Data? {
        async let logo = image(i.logo, maxPixels: 900)
        guard let art = await image(i.picture, maxPixels: Int(size.width)) else { return nil }
        return draw(i, art: art, logo: await logo)
    }

    private static func image(_ address: String?, maxPixels: Int) async -> UIImage? {
        guard let url = address.flatMap(URL.init(string:)), let (data, r) = try? await URLSession.shared.data(from: url),
              (r as? HTTPURLResponse)?.statusCode == 200, let src = CGImageSourceCreateWithData(data as CFData, nil),
              let img = CGImageSourceCreateThumbnailAtIndex(src, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: maxPixels,
                  kCGImageSourceCreateThumbnailWithTransform: true] as CFDictionary) else { return nil }
        return UIImage(cgImage: img)
    }

    private static func draw(_ i: TopShelfList.Item, art: UIImage, logo: UIImage?) -> Data? {
        // Measures are in the 1920 x 1080 points of a TV screen.
        let screen = CGSize(width: 1920, height: 1080), left: CGFloat = 190, width: CGFloat = 800 // clear of the full screen arrow at the left
        let format = UIGraphicsImageRendererFormat()
        format.scale = size.width / screen.width
        format.opaque = true
        format.preferredRange = .standard
        return UIGraphicsImageRenderer(size: screen, format: format).jpegData(withCompressionQuality: 0.75) { r in
            let c = r.cgContext
            let fill = max(screen.width / art.size.width, screen.height / art.size.height)
            let w = art.size.width * fill, h = art.size.height * fill
            art.draw(in: CGRect(x: (screen.width - w) / 2, y: (screen.height - h) / 2, width: w, height: h))
            func shade(_ from: CGFloat, _ start: CGPoint, _ end: CGPoint) {
                let colors = [UIColor.black.withAlphaComponent(from).cgColor, UIColor.black.withAlphaComponent(0).cgColor] as CFArray
                if let g = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: nil) { c.drawLinearGradient(g, start: start, end: end, options: []) }
            }
            shade(0.75, .zero, CGPoint(x: 1250, y: 0))
            shade(0.6, CGPoint(x: 0, y: 1080), CGPoint(x: 0, y: 500))

            // From the bottom up; the row of apps starts at about 780.
            var y: CGFloat = 700
            func text(_ s: String?, _ font: UIFont, _ alpha: CGFloat, lines: CGFloat, gap: CGFloat) {
                guard let s, !s.isEmpty else { return }
                let p = NSMutableParagraphStyle()
                p.lineBreakMode = .byWordWrapping
                let a = NSAttributedString(string: s, attributes: [.font: font, .foregroundColor: UIColor.white.withAlphaComponent(alpha), .paragraphStyle: p])
                let options: NSStringDrawingOptions = [.usesLineFragmentOrigin, .truncatesLastVisibleLine]
                let box = a.boundingRect(with: CGSize(width: width, height: ceil(font.lineHeight * lines) + 1), options: options, context: nil)
                y -= ceil(box.height)
                a.draw(with: CGRect(x: left, y: y, width: width, height: ceil(box.height)), options: options, context: nil)
                y -= gap
            }
            text(i.summary, .systemFont(ofSize: 27), 0.88, lines: 3, gap: 14)
            text(i.facts, .systemFont(ofSize: 27, weight: .semibold), 0.9, lines: 1, gap: 22)
            if let logo {
                let s = min(620 / logo.size.width, 200 / logo.size.height), lw = logo.size.width * s, lh = logo.size.height * s
                y -= lh
                c.saveGState()
                c.setShadow(offset: .zero, blur: 24, color: UIColor.black.withAlphaComponent(0.6).cgColor)
                logo.draw(in: CGRect(x: left, y: y, width: lw, height: lh))
                c.restoreGState()
                y -= 26
            } else {
                text(i.title, .systemFont(ofSize: 76, weight: .black), 1, lines: 2, gap: 20)
            }
            if let label = i.context, !label.isEmpty {
                let a = NSAttributedString(string: label, attributes: [.font: UIFont.systemFont(ofSize: 24, weight: .bold), .foregroundColor: UIColor.white])
                let s = a.size(), pill = CGRect(x: left, y: y - s.height - 14, width: s.width + 32, height: s.height + 14)
                UIColor(red: 0.95, green: 0.23, blue: 0.18, alpha: 1).setFill()
                UIBezierPath(roundedRect: pill, cornerRadius: pill.height / 2).fill()
                a.draw(at: CGPoint(x: pill.minX + 16, y: pill.minY + 7))
            }
        }
    }
}
#endif
