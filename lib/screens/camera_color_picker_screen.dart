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

  const CameraColorPickerScreen({
    super.key,
    this.initialRgb,
    this.initialFormula,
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

  Future<void> _capture() async {
    if (_controller == null || !_controller!.value.isInitialized) return;
    setState(() => _loading = true);
    try {
      final file = await _controller!.takePicture();
      final bytes = await file.readAsBytes();
      if (!mounted) return;
      final image = img.decodeImage(bytes);
      if (image == null) {
        setState(() {
          _error = 'تعذر قراءة الصورة';
          _loading = false;
        });
        return;
      }
      // أخذ عينة من المنتصف كما كان
      int r = 0, g = 0, b = 0, count = 0;
      final cx = image.width ~/ 2;
      final cy = image.height ~/ 2;
      const radius = 10;
      for (int y = cy - radius; y <= cy + radius; y++) {
        for (int x = cx - radius; x <= cx + radius; x++) {
          if (x < 0 || y < 0 || x >= image.width || y >= image.height) continue;
          final p = image.getPixel(x, y);
          r += p.r.toInt();
          g += p.g.toInt();
          b += p.b.toInt();
          count++;
        }
      }
      final rgb = count == 0 ? [0, 0, 0] : [r ~/ count, g ~/ count, b ~/ count];
      final res = ColorMixingEngine.inverseMix(rgb);
      if (!mounted) return;
      setState(() {
        _rgb = rgb;
        _result = res;
        _formula = res.formula;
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

  Future<void> _pickWindows() async {
    final file = await _picker.pickImage(source: ImageSource.gallery);
    if (!mounted || file == null) return;
    final bytes = await file.readAsBytes();
    if (!mounted) return;
    final image = img.decodeImage(bytes);
    if (image == null) return;
    // أخذ عينة من المنتصف كما كان
    int r = 0, g = 0, b = 0, count = 0;
    final cx = image.width ~/ 2;
    final cy = image.height ~/ 2;
    const radius = 10;
    for (int y = cy - radius; y <= cy + radius; y++) {
      for (int x = cx - radius; x <= cx + radius; x++) {
        if (x < 0 || y < 0 || x >= image.width || y >= image.height) continue;
        final p = image.getPixel(x, y);
        r += p.r.toInt();
        g += p.g.toInt();
        b += p.b.toInt();
        count++;
      }
    }
    final rgb = count == 0 ? [0, 0, 0] : [r ~/ count, g ~/ count, b ~/ count];
    final res = ColorMixingEngine.inverseMix(rgb);
    if (!mounted) return;
    setState(() {
      _rgb = rgb;
      _result = res;
      _formula = res.formula;
    });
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
          child: FloatingActionButton(
            onPressed: _capture,
            child: const Icon(Icons.camera),
          ),
        ),
      ],
    );
  }

  Widget _buildWindows(List<int> predicted, List<String> labels,
      List<Color> colors, List<int> values) {
    if (_rgb != null) {
      return _buildResult(predicted, labels, colors, values);
    }
    return Center(
      child: ElevatedButton(
          onPressed: _pickWindows, child: const Text('اختيار صورة')),
    );
  }

  Widget _buildResult(List<int> predicted, List<String> labels,
      List<Color> colors, List<int> values) {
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
                Text(labels[i],
                    style: TextStyle(
                        color: colors[i], fontWeight: FontWeight.bold)),
                const SizedBox(width: 8),
                Text('${values[i]}',
                    style: const TextStyle(fontWeight: FontWeight.bold)),
              ],
            ),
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
