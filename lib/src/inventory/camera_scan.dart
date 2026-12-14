import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:mobile_scanner/mobile_scanner.dart';

/// mobile_scanner 7.5.1 supports Android, iOS, macOS and web, but NOT Windows or
/// Linux (checked on pub.dev, Dec 2026). Windows tills use a USB scanner instead,
/// which needs no code: it types into the focused search box and presses Enter.
bool get cameraScanSupported =>
    !kIsWeb &&
    const {TargetPlatform.android, TargetPlatform.iOS, TargetPlatform.macOS}.contains(defaultTargetPlatform);

/// Opens the camera and returns the first barcode read, or null if cancelled.
Future<String?> scanWithCamera(BuildContext context) =>
    Navigator.of(context).push<String>(MaterialPageRoute(builder: (_) => const CameraScanScreen()));

/// Full-screen camera view. Pops with the barcode text as soon as one is read.
class CameraScanScreen extends StatefulWidget {
  const CameraScanScreen({super.key});

  @override
  State<CameraScanScreen> createState() => _CameraScanScreenState();
}

class _CameraScanScreenState extends State<CameraScanScreen> {
  // noDuplicates: the same code held in front of the camera is reported once.
  final _controller = MobileScannerController(detectionSpeed: DetectionSpeed.noDuplicates);
  bool _done = false;

  @override
  void dispose() {
    // Releases the camera. Fire-and-forget: the screen is closing anyway.
    _controller.dispose();
    super.dispose();
  }

  void _onDetect(BarcodeCapture capture) {
    if (_done) return;
    final code = capture.barcodes.map((b) => b.rawValue).nonNulls.where((v) => v.trim().isNotEmpty).firstOrNull;
    if (code == null) return;
    _done = true; // several frames can arrive before the screen closes
    Navigator.of(context).pop(code.trim());
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Scan barcode'),
        actions: [
          IconButton(
            tooltip: 'Torch',
            icon: const Icon(Icons.flashlight_on_outlined),
            onPressed: _controller.toggleTorch,
          ),
        ],
      ),
      body: Stack(
        fit: StackFit.expand,
        children: [
          MobileScanner(
            controller: _controller,
            onDetect: _onDetect,
            errorBuilder: (context, error) => Center(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Text(
                  error.errorCode == MobileScannerErrorCode.permissionDenied
                      ? 'Camera permission was refused. Allow the camera for Duka POS in the phone settings, '
                            'or type the barcode instead.'
                      : 'The camera could not start (${error.errorCode.name}). Type the barcode instead.',
                  textAlign: TextAlign.center,
                ),
              ),
            ),
          ),
          // A simple aiming box.
          Center(
            child: Container(
              width: 260,
              height: 160,
              decoration: BoxDecoration(
                border: Border.all(color: Colors.white, width: 3),
                borderRadius: BorderRadius.circular(12),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
