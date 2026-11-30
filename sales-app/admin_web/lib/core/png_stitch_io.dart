// Implementasi penggabungan PNG untuk platform non-web (test di VM).
//
// `toImage` di VM/Skia software tidak punya batas tekstur GPU browser, jadi
// menggambar potongan ke satu kanvas besar aman di sini.
import 'dart:typed_data';
import 'dart:ui' as ui;

Future<Uint8List> stitchPngSlices(
  List<Uint8List> slices, {
  required int width,
  required int height,
}) async {
  final recorder = ui.PictureRecorder();
  final canvas = ui.Canvas(recorder);
  final paint = ui.Paint();
  var y = 0.0;
  for (final bytes in slices) {
    final codec = await ui.instantiateImageCodec(bytes);
    final frame = await codec.getNextFrame();
    final image = frame.image;
    canvas.drawImage(image, ui.Offset(0, y), paint);
    y += image.height;
    image.dispose();
    codec.dispose();
  }
  final picture = recorder.endRecording();
  final output = await picture.toImage(width, height);
  final data = await output.toByteData(format: ui.ImageByteFormat.png);
  output.dispose();
  if (data == null) {
    throw StateError('Gagal menyusun gambar gabungan.');
  }
  return data.buffer.asUint8List();
}
