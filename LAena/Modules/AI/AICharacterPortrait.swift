import SwiftUI

/// 원본에서 얼굴의 중심과 원의 지름을 지정한다. 좌표는 각 축, 지름은 이미지 높이 기준이다.
struct AICharacterPortrait: View {
    private struct Framing {
        let ext: String
        let x, y, diameter: CGFloat

        init(_ ext: String, _ x: CGFloat, _ y: CGFloat, _ diameter: CGFloat) {
            self.ext = ext
            self.x = x
            self.y = y
            self.diameter = diameter
        }
    }

    private static let frames: [String: Framing] = [
        "tanya":   .init("webp", 0.502, 0.224, 0.225),
        "visha":   .init("webp", 0.457, 0.153, 0.180),
        "rerugen": .init("webp", 0.483, 0.094, 0.175),
        "memcho":  .init("jpg", 0.510, 0.500, 1.000),
        "miyako":  .init("jpg", 0.590, 0.500, 1.000),
        "kana":    .init("jpg", 0.455, 0.450, 0.900),
        "ichigo":  .init("png", 0.480, 0.279, 0.540),
        "ruby":    .init("jpg", 0.570, 0.500, 1.000),
        "aqua":    .init("jpg", 0.525, 0.500, 1.000),
        "akane":   .init("jpg", 0.532, 0.478, 0.950),
        "yor":     .init("jpg", 0.462, 0.292, 0.580),
        "loid":    .init("jpg", 0.383, 0.410, 0.820),
        "gojo":    .init("jpg", 0.495, 0.500, 1.000),
        "nanami":  .init("jpg", 0.492, 0.276, 0.550),
        "faye":    .init("png", 0.481, 0.490, 0.505),
        "spike":   .init("png", 0.510, 0.466, 0.505),
        "jet":     .init("png", 0.504, 0.485, 0.505)
    ]

    private static let cache = NSCache<NSString, UIImage>()
    private let image: UIImage
    private let framing: Framing
    private let size: CGFloat

    init?(id: String, size: CGFloat) {
        guard let framing = Self.frames[id] else { return nil }
        self.framing = framing
        self.size = size
        if let cached = Self.cache.object(forKey: id as NSString) {
            image = cached
        } else {
            guard let path = Bundle.main.path(forResource: "ai-portrait-" + id, ofType: framing.ext),
                  let loaded = UIImage(contentsOfFile: path) else { return nil }
            Self.cache.setObject(loaded, forKey: id as NSString)
            image = loaded
        }
    }

    var body: some View {
        let height = size / framing.diameter
        let width = height * image.size.width / image.size.height
        Image(uiImage: image).resizable()
            .frame(width: width, height: height)
            .offset(x: (0.5 - framing.x) * width, y: (0.5 - framing.y) * height)
            .frame(width: size, height: size)
    }
}
