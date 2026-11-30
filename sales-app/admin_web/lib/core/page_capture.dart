// Tangkap gambar penuh satu halaman admin (bukan hanya area yang terlihat).
//
// Konten halaman dibungkus [RepaintBoundary] dengan [GlobalKey], lalu
// [captureFullPage] merasterisasi boundary dalam potongan-potongan lewat
// `OffsetLayer.toImage` supaya tidak menabrak batas ukuran kanvas/tekstur
// browser. Tiap potongan langsung di-encode jadi PNG (pembacaan GPU kecil,
// terbukti aman), lalu potongan-potongan PNG digabung oleh
// [stitchPngSlices] (2D canvas di web, software rasterizer di test) dan
// hasilnya diunduh via [triggerBrowserDownload].
//
// PENTING: jangan menggabung potongan lewat `Picture.toImage` atau
// `Image.toByteData` pada satu gambar raksasa. Alokasi surface GPU sebesar
// halaman penuh (mis. 1138x16384 ke atas) gagal diam-diam di CanvasKit dan
// `makeImageSnapshot`/`encodeToBytes` mengembalikan null — penyebab crash
// "Null check operator used on a null value" pada web produksi.
//
// Ukuran akhir dijaga di bawah [kMaxCapturePixels]: kalau konten sangat
// tinggi, pixelRatio diturunkan otomatis sampai batas [kMinPixelRatio];
// lebih dari itu [PageCaptureTooTallException] dilempar agar pemanggil bisa
// menampilkan saran memperkecil filter.
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';

import 'png_stitch.dart';
import 'web_download.dart';

/// Menerima hasil PNG siap unduh. Default-nya [triggerBrowserDownload];
/// diganti di test supaya hasil rasterisasi bisa diverifikasi.
typedef PageCaptureDownload = void Function(Uint8List bytes, String filename);

/// Batas luas gambar akhir (lebar * tinggi piksel). 36M piksel ≈ 144 MB RGBA
/// untuk satu bitmap — masih nyaman untuk Chrome desktop, dan masih di bawah
/// batas luas canvas 2D browser (~268M piksel).
const int kMaxCapturePixels = 36 * 1024 * 1024;

const double _kMaxPixelRatio = 1.5;

/// PixelRatio minimum sebelum konten dinyatakan terlalu tinggi. 0.25 supaya
/// halaman sangat tinggi tetap bisa dicapture dengan hasil yang masih
/// terbaca, bukan gagal dengan error.
const double _kMinPixelRatio = 0.25;

/// Tinggi potongan logis per rasterisasi. Dikali pixelRatio maksimum (2.0)
/// tetap di bawah batas tekstur GPU browser yang umumnya 8192-16384 px.
const double _kSliceHeight = 3000;

/// Dimensi maksimum satu sisi gambar akhir. Di bawah batas dimensi canvas
/// 2D Chrome (65535) dengan margin aman.
const int _kMaxDimension = 32767;

/// Konten melebihi batas gambar satu file walau pixelRatio sudah minimum.
class PageCaptureTooTallException implements Exception {
  PageCaptureTooTallException(this.neededPixelRatio);

  /// PixelRatio yang dibutuhkan agar muat (selalu < [_kMinPixelRatio]).
  final double neededPixelRatio;

  @override
  String toString() =>
      'Konten terlalu tinggi untuk satu gambar. Saring baris lebih dulu, '
      'misalnya per divisi atau supplier.';
}

/// Tangkap seluruh isi [RepaintBoundary] (termasuk bagian di bawah lipatan
/// layar) dan unduh sebagai satu PNG.
///
/// [widthOverride] melebarkan area tangkapan melebihi lebar boundary, dipakai
/// halaman tabel yang saat capture sengaja dilepas dari scroll horizontal.
Future<void> captureFullPage({
  required GlobalKey boundaryKey,
  required String filename,
  double? widthOverride,
  PageCaptureDownload? onDownload,
}) async {
  final context = boundaryKey.currentContext;
  final renderObject = context?.findRenderObject();
  final boundary = renderObject is RenderRepaintBoundary ? renderObject : null;
  if (boundary == null || !boundary.hasSize || boundary.size.width < 1) {
    throw StateError('Halaman belum siap ditangkap.');
  }
  final size = boundary.size;
  final captureWidth = math.max(size.width, widthOverride ?? size.width);
  final captureHeight = size.height;

  // PixelRatio adaptif: jaga luas akhir di bawah batas kanvas, dan tiap
  // dimensi di bawah batas dimensi canvas 2D browser.
  final logicalArea = captureWidth * captureHeight;
  var pixelRatio = _kMaxPixelRatio;
  if (logicalArea * pixelRatio * pixelRatio > kMaxCapturePixels) {
    pixelRatio = math.sqrt(kMaxCapturePixels / logicalArea);
  }
  final dimensionRatio = math.min(
    _kMaxDimension / captureWidth,
    _kMaxDimension / captureHeight,
  );
  if (dimensionRatio < pixelRatio) {
    pixelRatio = dimensionRatio;
  }
  if (pixelRatio < _kMinPixelRatio) {
    throw PageCaptureTooTallException(pixelRatio);
  }

  // Rasterisasi per potongan supaya tiap `toImage` kecil. Pakai getter
  // `layer` (bukan `debugLayer`) karena `debugLayer` selalu null di build
  // release — penyebab tombol "Ambil Gambar" gagal di web produksi.
  // ignore: invalid_use_of_protected_member
  final layer = boundary.layer;
  if (layer is! OffsetLayer) {
    throw StateError('Layer halaman belum tersedia.');
  }
  final slices = <Uint8List>[];
  var offset = 0.0;
  while (offset < captureHeight - 0.5) {
    final sliceHeight = math.min(_kSliceHeight, captureHeight - offset);
    final image = await layer.toImage(
      Rect.fromLTWH(0, offset, captureWidth, sliceHeight),
      pixelRatio: pixelRatio,
    );
    // Encode tiap potongan langsung: gambar potongan maksimal ~4500 px
    // (3000 logis x ratio maksimum), jauh di bawah batas tekstur GPU.
    final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
    image.dispose();
    if (bytes == null) {
      throw StateError('Gagal menyusun gambar.');
    }
    slices.add(bytes.buffer.asUint8List());
    offset += sliceHeight;
  }
  if (slices.isEmpty) {
    throw StateError('Tidak ada konten untuk ditangkap.');
  }

  final stitched = await stitchPngSlices(
    slices,
    width: (captureWidth * pixelRatio).round(),
    height: (captureHeight * pixelRatio).round(),
  );
  final download = onDownload ?? triggerBrowserDownload;
  download(stitched, filename);
}
