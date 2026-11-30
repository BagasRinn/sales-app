import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:admin_web/core/page_capture.dart';

// Intersep unduhan: di VM stub-nya melempar UnsupportedError, tapi untuk
// test kita ganti dengan hook supaya bisa memverifikasi hasil akhir capture.
Uint8List? downloadedBytes;
String? downloadedFilename;

void main() {
  setUp(() {
    downloadedBytes = null;
    downloadedFilename = null;
  });

  // Helper: halaman dengan RepaintBoundary berukuran [size] di dalam scroll
  // vertikal, menunggu dua frame supaya boundary punya layer terpaint.
  Future<GlobalKey> pumpBoundary(WidgetTester tester, Size size) async {
    final key = GlobalKey();
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: size.width,
            child: SingleChildScrollView(
              child: RepaintBoundary(
                key: key,
                child: SizedBox(width: size.width, height: size.height),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump();
    return key;
  }

  testWidgets('halaman normal: rasterisasi selesai sampai unduhan (bukan '
      'StateError layer)', (tester) async {
    final key = await pumpBoundary(tester, const Size(300, 2000));
    // toImage butuh event loop asli → wajib runAsync di widget test.
    await tester.runAsync(
      () => captureFullPage(
        boundaryKey: key,
        filename: 'normal.png',
        onDownload: (bytes, filename) {
          downloadedBytes = bytes;
          downloadedFilename = filename;
        },
      ),
    );
    expect(downloadedFilename, 'normal.png');
    expect(downloadedBytes, isNotNull);
    expect(downloadedBytes, isNotEmpty);
    // PNG signature.
    expect(downloadedBytes!.sublist(0, 4), equals([137, 80, 78, 71]));
  });

  testWidgets('halaman tinggi: digabung dari potongan tanpa crash', (
    tester,
  ) async {
    // 200 x 15000 dengan pixelRatio 1.5 → output 300 x 22500 px. Rasterisasi
    // per potongan kecil + penggabungan di luar CanvasKit, jadi tidak menabrak
    // batas tekstur GPU yang dulu membuat capture crash di web produksi.
    final key = await pumpBoundary(tester, const Size(200, 15000));
    await tester.runAsync(() async {
      await captureFullPage(
        boundaryKey: key,
        filename: 'tall.png',
        onDownload: (bytes, filename) {
          downloadedBytes = bytes;
          downloadedFilename = filename;
        },
      );
      // Verifikasi hasil gabungan benar-benar satu PNG setinggi halaman.
      final codec = await ui.instantiateImageCodec(downloadedBytes!);
      final frame = await codec.getNextFrame();
      expect(frame.image.width, 300);
      expect(frame.image.height, 22500);
      frame.image.dispose();
      codec.dispose();
    });
    expect(downloadedFilename, 'tall.png');
    expect(downloadedBytes, isNotNull);
    expect(downloadedBytes!.sublist(0, 4), equals([137, 80, 78, 71]));
  });

  testWidgets('halaman lebih tinggi dari batas terendah pixelRatio: lempar '
      'PageCaptureTooTallException dengan pesan ramah', (tester) async {
    // 200 x 140000 → pixelRatio dibatasi dimensi jadi 32767/140000 = 0.234,
    // di bawah minimum 0.25 → harus melempar, bukan crash atau PNG sampah.
    final key = await pumpBoundary(tester, const Size(200, 140000));
    // Tidak butuh runAsync: TooTall dilempar sebelum rasterisasi apa pun.
    await expectLater(
      captureFullPage(
        boundaryKey: key,
        filename: 'tootall.png',
        onDownload: (bytes, filename) {},
      ),
      throwsA(isA<PageCaptureTooTallException>()),
    );
  });
}
