// Gabung potongan-potongan PNG hasil capture jadi satu PNG utuh.
//
// Dipakai page_capture.dart. Penggabungan sengaja dilakukan di luar
// CanvasKit: 2D canvas browser di web (tanpa batas tekstur GPU), software
// rasterizer di platform lain (test).
import 'png_stitch_io.dart'
    if (dart.library.html) 'png_stitch_web.dart'
    as impl;

import 'dart:typed_data';

/// Decode tiap PNG di [slices], gambar berurutan dari atas ke bawah di atas
/// kanvas [width]x[height] piksel, lalu encode hasilnya jadi PNG.
Future<Uint8List> stitchPngSlices(
  List<Uint8List> slices, {
  required int width,
  required int height,
}) => impl.stitchPngSlices(slices, width: width, height: height);
