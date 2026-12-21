import UIKit

enum ImageTools {
    /// 压缩证据照片：最长边 1600、JPEG 质量 0.7，上传和识别都更快，收费牌文字仍清楚。
    static func evidenceJPEG(from image: UIImage) -> Data? {
        let maxDimension = AppConfig.evidenceImageMaxDimension
        let size = image.size
        let scale = min(1, maxDimension / max(size.width, size.height, 1))
        let target = CGSize(width: (size.width * scale).rounded(), height: (size.height * scale).rounded())
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        let resized = UIGraphicsImageRenderer(size: target, format: format).image { _ in
            image.draw(in: CGRect(origin: .zero, size: target))
        }
        return resized.jpegData(compressionQuality: AppConfig.evidenceImageQuality)
    }

    /// 头像：裁成正方形，512px。
    static func avatarJPEG(from image: UIImage) -> Data? {
        let side = min(image.size.width, image.size.height)
        let crop = CGRect(x: (image.size.width - side) / 2, y: (image.size.height - side) / 2, width: side, height: side)
        let target = CGSize(width: 512, height: 512)
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        let rendered = UIGraphicsImageRenderer(size: target, format: format).image { _ in
            image.draw(in: CGRect(
                x: -crop.minX * target.width / side,
                y: -crop.minY * target.height / side,
                width: image.size.width * target.width / side,
                height: image.size.height * target.height / side
            ))
        }
        return rendered.jpegData(compressionQuality: 0.8)
    }
}
