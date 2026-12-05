import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';
import 'package:ffi/ffi.dart';
import 'package:flutter/services.dart';

// Win32 Kernel32 Beep(dwFreq, dwDuration)
typedef _BeepNative = Int32 Function(Uint32 dwFreq, Uint32 dwDuration);
typedef _BeepDart = int Function(int dwFreq, int dwDuration);

// Win32 Winspool types
final class _DocInfo1W extends Struct {
  external Pointer<Utf16> pDocName;
  external Pointer<Utf16> pOutputFile;
  external Pointer<Utf16> pDatatype;
}

typedef _OpenPrinterWNative = Int32 Function(
    Pointer<Utf16> pPrinterName, Pointer<IntPtr> phPrinter, Pointer<Void> pDefault);
typedef _OpenPrinterWDart = int Function(
    Pointer<Utf16> pPrinterName, Pointer<IntPtr> phPrinter, Pointer<Void> pDefault);

typedef _StartDocPrinterWNative = Uint32 Function(
    IntPtr hPrinter, Uint32 level, Pointer<_DocInfo1W> pDocInfo);
typedef _StartDocPrinterWDart = int Function(
    int hPrinter, int level, Pointer<_DocInfo1W> pDocInfo);

typedef _StartPagePrinterNative = Int32 Function(IntPtr hPrinter);
typedef _StartPagePrinterDart = int Function(int hPrinter);

typedef _WritePrinterNative = Int32 Function(
    IntPtr hPrinter, Pointer<Uint8> pBuf, Uint32 cbBuf, Pointer<Uint32> pcWritten);
typedef _WritePrinterDart = int Function(
    int hPrinter, Pointer<Uint8> pBuf, int cbBuf, Pointer<Uint32> pcWritten);

typedef _EndPagePrinterNative = Int32 Function(IntPtr hPrinter);
typedef _EndPagePrinterDart = int Function(int hPrinter);

typedef _EndDocPrinterNative = Int32 Function(IntPtr hPrinter);
typedef _EndDocPrinterDart = int Function(int hPrinter);

typedef _ClosePrinterNative = Int32 Function(IntPtr hPrinter);
typedef _ClosePrinterDart = int Function(int hPrinter);

class WindowsHardwareService {
  WindowsHardwareService._();

  static void playBeep({required bool success}) {
    if (!Platform.isWindows) {
      SystemSound.play(success ? SystemSoundType.click : SystemSoundType.alert);
      return;
    }
    try {
      final kernel32 = DynamicLibrary.open('kernel32.dll');
      final beep = kernel32.lookupFunction<_BeepNative, _BeepDart>('Beep');
      if (success) {
        beep(1850, 75);
      } else {
        beep(520, 110);
        beep(380, 140);
      }
    } catch (_) {
      SystemSound.play(success ? SystemSoundType.click : SystemSoundType.alert);
    }
  }

  /// Kirim perintah RAW ESC/POS ke printer Windows via winspool.drv
  /// untuk membuka Cash Drawer (ESC p pin t1 t2).
  static bool openCashDrawer({required String printerName, int pin = 0}) {
    if (!Platform.isWindows || printerName.trim().isEmpty) {
      return false;
    }
    final bytes = Uint8List.fromList([0x1B, 0x70, pin & 0x01, 25, 250]);
    return sendRawBytes(printerName: printerName, bytes: bytes, docName: 'Open Cash Drawer');
  }

  static bool sendRawBytes({
    required String printerName,
    required Uint8List bytes,
    String docName = 'ATAYATOKO RAW',
  }) {
    if (!Platform.isWindows || printerName.trim().isEmpty || bytes.isEmpty) {
      return false;
    }

    final winspool = DynamicLibrary.open('winspool.drv');
    final openPrinter = winspool.lookupFunction<_OpenPrinterWNative, _OpenPrinterWDart>('OpenPrinterW');
    final startDocPrinter =
        winspool.lookupFunction<_StartDocPrinterWNative, _StartDocPrinterWDart>('StartDocPrinterW');
    final startPagePrinter =
        winspool.lookupFunction<_StartPagePrinterNative, _StartPagePrinterDart>('StartPagePrinter');
    final writePrinter = winspool.lookupFunction<_WritePrinterNative, _WritePrinterDart>('WritePrinter');
    final endPagePrinter =
        winspool.lookupFunction<_EndPagePrinterNative, _EndPagePrinterDart>('EndPagePrinter');
    final endDocPrinter = winspool.lookupFunction<_EndDocPrinterNative, _EndDocPrinterDart>('EndDocPrinter');
    final closePrinter = winspool.lookupFunction<_ClosePrinterNative, _ClosePrinterDart>('ClosePrinter');

    final pName = printerName.trim().toNativeUtf16();
    final phPrinter = calloc<IntPtr>();
    final pDocName = docName.toNativeUtf16();
    final pDatatype = 'RAW'.toNativeUtf16();
    final pDocInfo = calloc<_DocInfo1W>();
    final pBytes = calloc<Uint8>(bytes.length);
    final pWritten = calloc<Uint32>();

    int hPrinter = 0;
    try {
      if (openPrinter(pName, phPrinter, nullptr) == 0) {
        return false;
      }
      hPrinter = phPrinter.value;

      pDocInfo.ref.pDocName = pDocName;
      pDocInfo.ref.pOutputFile = nullptr;
      pDocInfo.ref.pDatatype = pDatatype;

      if (startDocPrinter(hPrinter, 1, pDocInfo) == 0) {
        return false;
      }

      try {
        if (startPagePrinter(hPrinter) != 0) {
          try {
            pBytes.asTypedList(bytes.length).setAll(0, bytes);
            final ok = writePrinter(hPrinter, pBytes, bytes.length, pWritten) != 0;
            return ok && pWritten.value == bytes.length;
          } finally {
            endPagePrinter(hPrinter);
          }
        }
        return false;
      } finally {
        endDocPrinter(hPrinter);
      }
    } catch (_) {
      return false;
    } finally {
      if (hPrinter != 0) {
        closePrinter(hPrinter);
      }
      calloc.free(pName);
      calloc.free(phPrinter);
      calloc.free(pDocName);
      calloc.free(pDatatype);
      calloc.free(pDocInfo);
      calloc.free(pBytes);
      calloc.free(pWritten);
    }
  }
}

