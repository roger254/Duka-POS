import 'package:barcode/barcode.dart';
import 'package:flutter/material.dart';

/// A QR code drawn from [data], black on a white square (scanners need the contrast,
/// so it stays white in dark mode too).
class QrCodeView extends StatelessWidget {
  const QrCodeView({super.key, required this.data, this.size = 200});

  final String data;
  final double size;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: size,
      height: size,
      padding: const EdgeInsets.all(12), // the quiet zone scanners look for
      decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(12)),
      child: CustomPaint(painter: _QrPainter(data)),
    );
  }
}

class _QrPainter extends CustomPainter {
  _QrPainter(this.data);
  final String data;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()..color = Colors.black;
    final elements = Barcode.qrCode(errorCorrectLevel: BarcodeQRCorrectionLevel.medium)
        .make(data, width: size.width, height: size.height);
    for (final e in elements) {
      if (e is BarcodeBar && e.black) {
        // A hair wider so neighbouring squares don't leave seams when scaled.
        canvas.drawRect(Rect.fromLTWH(e.left, e.top, e.width + 0.3, e.height + 0.3), paint);
      }
    }
  }

  @override
  bool shouldRepaint(_QrPainter old) => old.data != data;
}
