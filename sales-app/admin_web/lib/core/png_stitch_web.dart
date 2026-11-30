// Implementasi penggabungan PNG untuk web: 2D canvas browser.
//
// Canvas 2D tidak lewat WebGL/CanvasKit, jadi tidak kena batas tekstur GPU
// yang membuat alokasi surface raksasa gagal diam-diam (crash produksi).
// Decode pakai <img> + data URL — data URL tidak men-taint canvas, sehingga
// toDataURL tetap boleh dipanggil.
import 'dart:async';
import 'dart:convert';
import 'dart:js_interop';
import 'dart:typed_data';

// ignore: avoid_web_libraries_in_flutter
import 'package:web/web.dart' as web;

Future<Uint8List> stitchPngSlices(
  List<Uint8List> slices, {
  required int width,
  required int height,
}) async {
  final canvas = web.HTMLCanvasElement();
  canvas.width = width;
  canvas.height = height;
  final ctx = canvas.getContext('2d') as web.CanvasRenderingContext2D;

  var y = 0;
  for (final bytes in slices) {
    final img = web.HTMLImageElement();
    final decoded = Completer<void>();
    img.onload = ((web.Event _) => decoded.complete()).toJS;
    img.onerror = ((web.Event _) => decoded.completeError(
      StateError('Potongan gambar gagal decode.'),
    )).toJS;
    img.src = 'data:image/png;base64,${base64Encode(bytes)}';
    await decoded.future;
    ctx.drawImage(img, 0, y);
    y += img.naturalHeight;
  }

  final dataUrl = canvas.toDataURL('image/png');
  final comma = dataUrl.indexOf(',');
  if (comma < 0) {
    throw StateError('Gagal meng-encode gambar gabungan.');
  }
  return base64Decode(dataUrl.substring(comma + 1));
}
