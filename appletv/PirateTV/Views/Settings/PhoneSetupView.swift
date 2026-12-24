import SwiftUI
import CoreImage.CIFilterBuiltins

/// A code to scan with your phone: it opens the server's own page, where typing playlists,
/// logins and add-on links is much easier than with the remote.
struct PhoneSetupView: View {
    let url: String

    var body: some View {
        HStack(spacing: 90) {
            if let img = Self.qr(url) {
                Image(uiImage: img)
                    .interpolation(.none)
                    .resizable()
                    .frame(width: 440, height: 440)
                    .padding(30)
                    .background(RoundedRectangle(cornerRadius: 36, style: .continuous).fill(Color.white))
            }
            VStack(alignment: .leading, spacing: 22) {
                Text("Set up on your phone").font(Theme.display(56)).foregroundStyle(.white)
                Text("Point your phone's camera at the code and tap the link. Your server's page opens, and you can add playlists, logins and add-ons there with your phone's keyboard.")
                    .font(Theme.ui(25)).foregroundStyle(Theme.soft).lineSpacing(5)
                    .frame(maxWidth: 760, alignment: .leading)
                Text(url).font(Theme.ui(24, .semibold)).foregroundStyle(Theme.accent)
                Text("Your phone needs to be on the same Wi-Fi as the server.").font(Theme.ui(21)).foregroundStyle(Theme.dim)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.bg.ignoresSafeArea())
    }

    static func qr(_ text: String) -> UIImage? {
        let f = CIFilter.qrCodeGenerator()
        f.message = Data(text.utf8)
        f.correctionLevel = "M"
        guard let out = f.outputImage?.transformed(by: CGAffineTransform(scaleX: 12, y: 12)),
              let cg = CIContext().createCGImage(out, from: out.extent) else { return nil }
        return UIImage(cgImage: cg)
    }
}
