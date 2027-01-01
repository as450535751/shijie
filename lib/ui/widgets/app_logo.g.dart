part of 'app_logo.dart';

const _logoExtent = 512.0;
const _seaColors = [Color(0xFF12A6EB), Color(0xFF0870E9), Color(0xFF2142D7)];
const _sailColor = Color(0xFFFFFFFF);
const _waveColor = Color(0xFF78FAE6);

final _tilePath = Path()
  ..moveTo(256, 0)
  ..cubicTo(361, 0, 414, 0, 452, 27)
  ..cubicTo(465, 36, 476, 47, 485, 60)
  ..cubicTo(512, 98, 512, 151, 512, 256)
  ..cubicTo(512, 361, 512, 414, 485, 452)
  ..cubicTo(476, 465, 465, 476, 452, 485)
  ..cubicTo(414, 512, 361, 512, 256, 512)
  ..cubicTo(151, 512, 98, 512, 60, 485)
  ..cubicTo(47, 476, 36, 465, 27, 452)
  ..cubicTo(0, 414, 0, 361, 0, 256)
  ..cubicTo(0, 151, 0, 98, 27, 60)
  ..cubicTo(36, 47, 47, 36, 60, 27)
  ..cubicTo(98, 0, 151, 0, 256, 0)
  ..close();

final _sailPath = Path()
  ..moveTo(150, 116)
  ..cubicTo(143, 94, 160, 79, 183, 90)
  ..cubicTo(277, 134, 353, 172, 402, 207)
  ..cubicTo(420, 220, 420, 238, 397, 251)
  ..cubicTo(314, 298, 236, 300, 155, 330)
  ..cubicTo(139, 336, 126, 323, 135, 305)
  ..cubicTo(167, 245, 174, 187, 150, 116)
  ..close();

final _wavePath = Path()
  ..moveTo(83, 373)
  ..cubicTo(180, 338, 280, 385, 417, 278)
  ..cubicTo(430, 268, 440, 278, 433, 291)
  ..cubicTo(347, 438, 214, 382, 90, 395)
  ..cubicTo(69, 397, 66, 379, 83, 373)
  ..close();
