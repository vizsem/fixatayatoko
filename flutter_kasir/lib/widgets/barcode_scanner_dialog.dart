import 'dart:io';
import 'package:flutter/material.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:permission_handler/permission_handler.dart';

class BarcodeScannerDialog extends StatefulWidget {
  const BarcodeScannerDialog({super.key});

  static Future<String?> scan(BuildContext context) async {
    if (!Platform.isAndroid && !Platform.isIOS) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Kamera scanner tersedia di HP Android/iOS. Di Windows gunakan USB Barcode Scanner.'),
        ),
      );
      return null;
    }
    return Navigator.of(context).push<String>(
      MaterialPageRoute(
        fullscreenDialog: true,
        builder: (_) => const BarcodeScannerDialog(),
      ),
    );
  }

  @override
  State<BarcodeScannerDialog> createState() => _BarcodeScannerDialogState();
}

class _BarcodeScannerDialogState extends State<BarcodeScannerDialog> {
  MobileScannerController? _ctrl;
  bool _handled = false;
  bool _checkingPermission = true;
  bool _hasPermission = false;
  bool _permanentlyDenied = false;

  @override
  void initState() {
    super.initState();
    _initCameraPermission();
  }

  Future<void> _initCameraPermission() async {
    try {
      var status = await Permission.camera.status;
      if (!status.isGranted) {
        status = await Permission.camera.request();
      }
      if (!mounted) return;
      if (status.isGranted) {
        _ctrl = MobileScannerController(
          detectionSpeed: DetectionSpeed.normal,
          facing: CameraFacing.back,
        );
        setState(() {
          _hasPermission = true;
          _checkingPermission = false;
        });
      } else {
        setState(() {
          _hasPermission = false;
          _permanentlyDenied = status.isPermanentlyDenied;
          _checkingPermission = false;
        });
      }
    } catch (_) {
      if (mounted) {
        setState(() {
          _hasPermission = false;
          _checkingPermission = false;
        });
      }
    }
  }

  @override
  void dispose() {
    _ctrl?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        backgroundColor: const Color(0xFF0F172A),
        foregroundColor: Colors.white,
        title: const Text('Scan Barcode Produk', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
        actions: [
          if (_hasPermission && _ctrl != null) ...[
            IconButton(
              icon: const Icon(Icons.flash_on),
              onPressed: () => _ctrl!.toggleTorch(),
            ),
            IconButton(
              icon: const Icon(Icons.cameraswitch),
              onPressed: () => _ctrl!.switchCamera(),
            ),
          ],
        ],
      ),
      body: _checkingPermission
          ? const Center(child: CircularProgressIndicator(color: Colors.white))
          : !_hasPermission
              ? Center(
                  child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Icon(Icons.no_photography_outlined, size: 56, color: Colors.white70),
                        const SizedBox(height: 14),
                        const Text(
                          'Izin Kamera Diperlukan',
                          style: TextStyle(color: Colors.white, fontSize: 17, fontWeight: FontWeight.w800),
                        ),
                        const SizedBox(height: 8),
                        const Text(
                          'Aktifkan izin kamera agar aplikasi dapat memindai barcode produk.',
                          textAlign: TextAlign.center,
                          style: TextStyle(color: Colors.white70, fontSize: 13),
                        ),
                        const SizedBox(height: 18),
                        FilledButton.icon(
                          onPressed: () {
                            if (_permanentlyDenied) {
                              openAppSettings();
                            } else {
                              _initCameraPermission();
                            }
                          },
                          icon: const Icon(Icons.settings),
                          label: Text(_permanentlyDenied ? 'Buka Pengaturan HP' : 'Izinkan Kamera'),
                        ),
                      ],
                    ),
                  ),
                )
              : Stack(
                  children: [
                    MobileScanner(
                      controller: _ctrl!,
                      onDetect: (capture) {
                        if (_handled) return;
                        for (final barcode in capture.barcodes) {
                          final code = barcode.rawValue?.trim();
                          if (code != null && code.isNotEmpty) {
                            _handled = true;
                            Navigator.of(context).pop(code);
                            break;
                          }
                        }
                      },
                    ),
                    Center(
                      child: Container(
                        width: 260,
                        height: 140,
                        decoration: BoxDecoration(
                          border: Border.all(color: const Color(0xFF34D399), width: 2.5),
                          borderRadius: BorderRadius.circular(14),
                        ),
                      ),
                    ),
                    const Positioned(
                      left: 16,
                      right: 16,
                      bottom: 28,
                      child: Text(
                        'Arahkan kamera belakang ke barcode produk',
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          color: Colors.white,
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                          shadows: [Shadow(blurRadius: 6, color: Colors.black)],
                        ),
                      ),
                    ),
                  ],
                ),
    );
  }
}
