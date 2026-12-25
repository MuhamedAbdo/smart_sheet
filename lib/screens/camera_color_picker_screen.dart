import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:camera/camera.dart';
import 'package:image/image.dart' as img;
import 'package:image_picker/image_picker.dart';
import '../color/cmyk.dart';
import '../color/color_mixing_engine.dart';

class CameraColorPickerResult {
  final List<int> targetRgb;
  final CMYK formula;

  CameraColorPickerResult({
    required List<int> targetRgb,
    required this.formula,
  }) : targetRgb = List<int>.unmodifiable(targetRgb);
}

class CameraColorPickerScreen extends StatefulWidget {
  @visibleForTesting
  final List<int>? initialRgb;
  @visibleForTesting
  final CMYK? initialFormula;
  @visibleForTesting
  final Uint8List? initialImageBytes;

  const CameraColorPickerScreen({
    super.key,
    this.initialRgb,
    this.initialFormula,
    this.initialImageBytes,
  });

  @override
  State<CameraColorPickerScreen> createState() =>
      _CameraColorPickerScreenState();
}

class _CameraColorPickerScreenState extends State<CameraColorPickerScreen> {
  CameraController? _controller;
  List<CameraDescription> _cameras = [];
  bool _initializing = true;
  String? _error;
  final ImagePicker _picker = ImagePicker();
  List<int>? _rgb;
  Uint8List? _selectionImageBytes;
  img.Image? _selectionImage;
  Offset _selectionPosition = const Offset(0.5, 0.5);
  ColorMixResult? _result;
  CMYK _formula = CMYK(0, 0, 0, 0);
  bool _loading = false;

  bool get _isWindows => !kIsWeb && Platform.isWindows;

  @override
  void initState() {
    super.initState();
    if (widget.initialRgb != null) {
      _rgb = List<int>.from(widget.initialRgb!);
      _formula =
          widget.initialFormula ?? ColorMixingEngine.inverseMix(_rgb!).formula;
      _initializing = false;
    } else if (widget.initialImageBytes != null) {
      _selectionImageBytes = Uint8List.fromList(widget.initialImageBytes!);
      _selectionImage = img.decodeImage(_selectionImageBytes!);
      _initializing = false;
      if (_selectionImage == null) _error = 'تعذر قراءة الصورة';
    } else if (_isWindows) {
      _initializing = false;
    } else {
      _initCamera();
    }
  }

  Future<void> _initCamera() async {
    try {
      _cameras = await availableCameras();
      if (!mounted) return;
      if (_cameras.isEmpty) {
        setState(() {
          _error = 'لا توجد كاميرا';
          _initializing = false;
        });
        return;
      }
      _controller = CameraController(_cameras.first, ResolutionPreset.medium,
          enableAudio: false);
      await _controller!.initialize();
      if (!mounted) return;
      setState(() => _initializing = false);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = 'خطأ تهيئة الكاميرا: $e';
        _initializing = false;
      });
    }
  }

  @override
  void dispose() {
    _controller?.dispose();
    super.dispose();
  }

  Future<void> _processBytes(Uint8List bytes) async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final image = img.decodeImage(bytes);
      if (image == null) {
        setState(() {
          _error = 'تعذر قراءة الصورة';
          _loading = false;
        });
        return;
      }
      _applySample(image, image.width ~/ 2, image.height ~/ 2);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = 'خطأ: $e';
        _loading = false;
      });
    }
  }

  Future<void> _prepareImageSelection(Uint8List bytes) async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final image = img.decodeImage(bytes);
      if (image == null) {
        setState(() {
          _error = 'تعذر قراءة الصورة';
          _loading = false;
        });
        return;
      }
      if (!mounted) return;
      setState(() {
        _selectionImageBytes = bytes;
        _selectionImage = image;
        _selectionPosition = const Offset(0.5, 0.5);
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = 'خطأ: $e';
        _loading = false;
      });
    }
  }

  void _applySample(img.Image image, int centerX, int centerY) {
    int r = 0, g = 0, b = 0, count = 0;
    const radius = 10;
    for (int y = centerY - radius; y <= centerY + radius; y++) {
      for (int x = centerX - radius; x <= centerX + radius; x++) {
        if (x < 0 || y < 0 || x >= image.width || y >= image.height) continue;
        final pixel = image.getPixel(x, y);
        r += pixel.r.toInt();
        g += pixel.g.toInt();
        b += pixel.b.toInt();
        count++;
      }
    }
    final rgb = count == 0 ? [0, 0, 0] : [r ~/ count, g ~/ count, b ~/ count];
    final result = ColorMixingEngine.inverseMix(rgb);
    if (!mounted) return;
    setState(() {
      _selectionImageBytes = null;
      _selectionImage = null;
      _rgb = rgb;
      _result = result;
      _formula = result.formula;
      _loading = false;
    });
  }

  void _confirmImageSelection() {
    final image = _selectionImage;
    if (image == null) return;
    final x =
        (_selectionPosition.dx * image.width).floor().clamp(0, image.width - 1);
    final y = (_selectionPosition.dy * image.height)
        .floor()
        .clamp(0, image.height - 1);
    _applySample(image, x, y);
  }

  void _moveSelection(Offset localPosition, Rect imageRect) {
    if (imageRect.isEmpty) return;
    setState(() {
      _selectionPosition = Offset(
        ((localPosition.dx - imageRect.left) / imageRect.width)
            .clamp(0.0, 1.0)
            .toDouble(),
        ((localPosition.dy - imageRect.top) / imageRect.height)
            .clamp(0.0, 1.0)
            .toDouble(),
      );
    });
  }

  Future<void> _capture() async {
    if (_controller == null || !_controller!.value.isInitialized) return;
    setState(() => _loading = true);
    try {
      final file = await _controller!.takePicture();
      final bytes = await file.readAsBytes();
      if (!mounted) return;
      await _processBytes(bytes);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = 'خطأ: $e';
        _loading = false;
      });
    }
  }

  Future<void> _pickGallery() async {
    final file = await _picker.pickImage(source: ImageSource.gallery);
    if (!mounted || file == null) return;
    final bytes = await file.readAsBytes();
    if (!mounted) return;
    await _prepareImageSelection(bytes);
  }

  Future<void> _pickWindows() async {
    final file = await _picker.pickImage(source: ImageSource.gallery);
    if (!mounted || file == null) return;
    final bytes = await file.readAsBytes();
    if (!mounted) return;
    await _prepareImageSelection(bytes);
  }

  void _updateComponent(int index, int value) {
    final c = index == 0 ? value : _formula.c;
    final m = index == 1 ? value : _formula.m;
    final y = index == 2 ? value : _formula.y;
    final k = index == 3 ? value : _formula.k;
    setState(() => _formula = CMYK(c, m, y, k));
  }

  @override
  Widget build(BuildContext context) {
    final predicted = ColorMixingEngine.forwardMix(_formula);
    final labels = ['C — سماوي', 'M — ماجنتا', 'Y — أصفر', 'K — أسود'];
    final colors = [Colors.cyan, Colors.pink, Colors.yellow, Colors.black];
    final values = [_formula.c, _formula.m, _formula.y, _formula.k];
    return Scaffold(
      appBar: AppBar(title: const Text('التقاط لون')),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _isWindows
              ? _buildWindows(predicted, labels, colors, values)
              : _buildAndroid(predicted, labels, colors, values),
    );
  }

  Widget _buildAndroid(List<int> predicted, List<String> labels,
      List<Color> colors, List<int> values) {
    if (_initializing) return const Center(child: CircularProgressIndicator());
    if (_error != null) return Center(child: Text(_error!));
    if (_selectionImage != null) return _buildImageSelection();
    if (_rgb != null) {
      return _buildResult(predicted, labels, colors, values);
    }
    return Stack(
      alignment: Alignment.center,
      children: [
        if (_controller != null && _controller!.value.isInitialized)
          CameraPreview(_controller!),
        const Icon(Icons.close, size: 48, color: Colors.red),
        Positioned(
          bottom: 24,
          left: 24,
          child: FloatingActionButton(
            heroTag: null,
            onPressed: _pickGallery,
            child: const Icon(Icons.photo_library),
          ),
        ),
        Positioned(
          bottom: 24,
          child: FloatingActionButton(
            heroTag: null,
            onPressed: _capture,
            child: const Icon(Icons.camera),
          ),
        ),
      ],
    );
  }

  Widget _buildWindows(List<int> predicted, List<String> labels,
      List<Color> colors, List<int> values) {
    if (_selectionImage != null) return _buildImageSelection();
    if (_rgb != null) {
      return _buildResult(predicted, labels, colors, values);
    }
    return Center(
      child: ElevatedButton(
          onPressed: _pickWindows, child: const Text('اختيار صورة')),
    );
  }

  Widget _buildImageSelection() {
    final image = _selectionImage!;
    final imageBytes = _selectionImageBytes!;
    return Column(
      children: [
        Expanded(
          child: LayoutBuilder(
            builder: (context, constraints) {
              final viewportSize =
                  Size(constraints.maxWidth, constraints.maxHeight);
              final sourceSize =
                  Size(image.width.toDouble(), image.height.toDouble());
              final fittedSizes =
                  applyBoxFit(BoxFit.contain, sourceSize, viewportSize);
              final imageRect = Alignment.center.inscribe(
                fittedSizes.destination,
                Offset.zero & viewportSize,
              );
              final markerPosition = Offset(
                imageRect.left + imageRect.width * _selectionPosition.dx,
                imageRect.top + imageRect.height * _selectionPosition.dy,
              );
              return GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTapDown: (details) =>
                    _moveSelection(details.localPosition, imageRect),
                onPanStart: (details) =>
                    _moveSelection(details.localPosition, imageRect),
                onPanUpdate: (details) =>
                    _moveSelection(details.localPosition, imageRect),
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    Image.memory(imageBytes, fit: BoxFit.contain),
                    Positioned(
                      left: markerPosition.dx - 22,
                      top: markerPosition.dy - 22,
                      child: IgnorePointer(
                        child: Container(
                          padding: const EdgeInsets.all(3),
                          decoration: const BoxDecoration(
                            color: Colors.black54,
                            shape: BoxShape.circle,
                          ),
                          child: const Icon(
                            Icons.close,
                            color: Colors.redAccent,
                            size: 38,
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              );
            },
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
          child: Column(
            children: [
              const Text(
                'اسحب علامة X إلى اللون المطلوب، ثم حدّد اللون',
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 8),
              Row(
                children: [
                  Expanded(
                    child: ElevatedButton.icon(
                      onPressed: _confirmImageSelection,
                      icon: const Icon(Icons.colorize),
                      label: const Text('تحديد اللون'),
                    ),
                  ),
                  const SizedBox(width: 8),
                  TextButton(
                    onPressed: _isWindows ? _pickWindows : _pickGallery,
                    child: const Text('صورة أخرى'),
                  ),
                ],
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildResult(List<int> predicted, List<String> labels,
      List<Color> colors, List<int> values) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return SingleChildScrollView(
      padding: const EdgeInsets.all(16),
      child: Column(
        children: [
          Container(
              width: 80,
              height: 80,
              color: Color.fromRGBO(_rgb![0], _rgb![1], _rgb![2], 1)),
          Text('RGB: ${_rgb![0]}, ${_rgb![1]}, ${_rgb![2]}'),
          const SizedBox(height: 12),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceEvenly,
            children: [
              Column(children: [
                const Text('مستهدف'),
                Container(
                    width: 60,
                    height: 60,
                    color: Color.fromRGBO(_rgb![0], _rgb![1], _rgb![2], 1))
              ]),
              Column(children: [
                const Text('متوقع'),
                Container(
                    width: 60,
                    height: 60,
                    color: Color.fromRGBO(
                        predicted[0], predicted[1], predicted[2], 1))
              ]),
            ],
          ),
          const SizedBox(height: 8),
          Text(
              'C:${_formula.c} M:${_formula.m} Y:${_formula.y} K:${_formula.k}'),
          if (_result != null)
            Text('ΔE: ${_result!.deltaE.toStringAsFixed(2)}'),
          for (int i = 0; i < 4; i++) ...[
            Row(
              children: [
                if (i == 3 && isDark)
                  Container(
                    width: 12,
                    height: 12,
                    margin: const EdgeInsetsDirectional.only(end: 6),
                    decoration: BoxDecoration(
                      color: Colors.black,
                      shape: BoxShape.circle,
                      border: Border.all(color: Colors.white70),
                    ),
                  ),
                Text(labels[i],
                    style: TextStyle(
                        color: i == 3 && isDark
                            ? Theme.of(context).colorScheme.onSurface
                            : colors[i],
                        fontWeight: FontWeight.bold)),
                const SizedBox(width: 8),
                Text('${values[i]}',
                    style: const TextStyle(fontWeight: FontWeight.bold)),
              ],
            ),
            if (i == 3 && isDark)
              SizedBox(
                height: 48,
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    Positioned(
                      left: 12,
                      right: 12,
                      top: 20,
                      child: Container(
                        key: const ValueKey('black-slider-contrast-track'),
                        height: 8,
                        decoration: BoxDecoration(
                          color: Colors.white70,
                          borderRadius: BorderRadius.circular(4),
                        ),
                      ),
                    ),
                    Slider(
                      activeColor: colors[i],
                      value: values[i].toDouble(),
                      min: 0,
                      max: 100,
                      onChanged: (v) => _updateComponent(i, v.round()),
                    ),
                  ],
                ),
              )
            else
              Slider(
                activeColor: colors[i],
                value: values[i].toDouble(),
                min: 0,
                max: 100,
                onChanged: (v) => _updateComponent(i, v.round()),
              ),
          ],
          ElevatedButton(
            onPressed: () {
              final normalized = normalizeTo100(_formula);
              setState(() => _formula = normalized);
            },
            child: const Text('ضبط النسب 100%'),
          ),
          const SizedBox(height: 8),
          ElevatedButton(
            onPressed: _rgb == null
                ? null
                : () {
                    final res = ColorMixingEngine.inverseMix(_rgb!);
                    setState(() {
                      _formula = res.formula;
                      _result = res;
                    });
                  },
            child: const Text('استعادة المتوقع للمستهدف'),
          ),
          const SizedBox(height: 16),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceEvenly,
            children: [
              TextButton(
                  onPressed: () => Navigator.pop(context),
                  child: const Text('إلغاء')),
              ElevatedButton(
                onPressed: _rgb == null
                    ? null
                    : () => Navigator.pop(
                          context,
                          CameraColorPickerResult(
                            targetRgb: _rgb!,
                            formula: _formula,
                          ),
                        ),
                child: const Text('تأكيد'),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
