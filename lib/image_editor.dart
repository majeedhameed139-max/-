import 'dart:typed_data';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'edit_state.dart';

class EditResult {
  final Uint8List bytes; // الناتج (أو الأصل نفسه إن لم يُعدَّل شيء)
  final EditState state;
  EditResult(this.bytes, this.state);
}

class ImageEditor extends StatefulWidget {
  final Uint8List original;
  final double? targetAspect;
  final EditState? initial;
  const ImageEditor({super.key, required this.original, this.targetAspect, this.initial});
  @override
  State<ImageEditor> createState() => _ImageEditorState();
}

class _ImageEditorState extends State<ImageEditor> with SingleTickerProviderStateMixin {
  late EditState st = widget.initial?.clone() ?? EditState();
  final List<EditState> undo = [], redo = [];
  Uint8List? small, preview;
  double smallAspect = 1;
  bool busy = false, dirty = false, showOriginal = false, saving = false;
  late final TabController tabs = TabController(length: 4, vsync: this)
    ..addListener(() => setState(() {}));

  @override
  void initState() {
    super.initState();
    _init();
  }

  Future<void> _init() async {
    small = await compute(processImage,
        {'bytes': widget.original, 'state': EditState().toMap(), 'maxSide': 1000});
    final d = await decodeImageFromList(small!);
    smallAspect = d.width / d.height;
    await _refresh();
  }

  Future<void> _refresh() async {
    if (small == null) return;
    if (busy) {
      dirty = true;
      return;
    }
    busy = true;
    final out = await compute(processImage, {'bytes': small, 'state': st.toMap()});
    busy = false;
    if (!mounted) return;
    setState(() => preview = out);
    if (dirty) {
      dirty = false;
      _refresh();
    }
  }

  void _push() {
    undo.add(st.clone());
    redo.clear();
  }

  void _change(void Function() f) {
    _push();
    setState(f);
    _refresh();
  }

  void _doUndo() {
    if (undo.isEmpty) return;
    redo.add(st.clone());
    setState(() => st = undo.removeLast());
    _refresh();
  }

  void _doRedo() {
    if (redo.isEmpty) return;
    undo.add(st.clone());
    setState(() => st = redo.removeLast());
    _refresh();
  }

  Future<void> _save() async {
    setState(() => saving = true);
    if (st.isDefault) {
      Navigator.pop(context, EditResult(widget.original, st));
      return;
    }
    final out = await compute(processImage,
        {'bytes': widget.original, 'state': st.toMap()});
    if (mounted) Navigator.pop(context, EditResult(out, st));
  }

  Widget _slider(String label, double v, double min, double max, void Function(double) set) {
    return Row(children: [
      SizedBox(width: 84, child: Text(label, style: const TextStyle(fontSize: 12))),
      Expanded(
        child: Slider(
          value: v.clamp(min, max),
          min: min,
          max: max,
          onChangeStart: (_) => _push(),
          onChanged: (x) => setState(() => set(x)),
          onChangeEnd: (_) => _refresh(),
        ),
      ),
    ]);
  }

  // ---------- التبويبات ----------
  Widget _enhanceTab() => ListView(padding: const EdgeInsets.symmetric(horizontal: 12), children: [
        Wrap(spacing: 8, children: [
          ActionChip(
              label: const Text('تحسين النص'),
              onPressed: () => _change(() {
                    st.contrast = 0.25;
                    st.sharpen = 0.5;
                    st.whiten = 0.4;
                  })),
          FilterChip(
              label: const Text('أبيض وأسود'),
              selected: st.gray,
              onSelected: (v) => _change(() => st.gray = v)),
        ]),
        _slider('تبييض الخلفية', st.whiten, 0, 1, (x) => st.whiten = x),
        _slider('تفتيح الظلال', st.shadows, 0, 1, (x) => st.shadows = x),
        _slider('السطوع', st.brightness, -1, 1, (x) => st.brightness = x),
        _slider('التباين', st.contrast, -1, 1, (x) => st.contrast = x),
        _slider('التشبع', st.saturation, -1, 1, (x) => st.saturation = x),
        _slider('الحدة', st.sharpen, 0, 1, (x) => st.sharpen = x),
        _slider('تقليل التشويش', st.denoise, 0, 1, (x) => st.denoise = x),
      ]);

  Widget _adjustTab() => ListView(padding: const EdgeInsets.symmetric(horizontal: 12), children: [
        Wrap(spacing: 4, children: [
          IconButton(
              tooltip: 'تدوير 90 يمين',
              onPressed: () => _change(() => st.quarter = (st.quarter + 1) % 4),
              icon: const Icon(Icons.rotate_90_degrees_cw)),
          IconButton(
              tooltip: 'تدوير 180',
              onPressed: () => _change(() => st.quarter = (st.quarter + 2) % 4),
              icon: const Icon(Icons.screen_rotation)),
          IconButton(
              tooltip: 'تدوير 270',
              onPressed: () => _change(() => st.quarter = (st.quarter + 3) % 4),
              icon: const Icon(Icons.rotate_90_degrees_ccw)),
          IconButton(
              tooltip: 'قلب أفقي',
              onPressed: () => _change(() => st.flipH = !st.flipH),
              icon: const Icon(Icons.flip)),
          IconButton(
              tooltip: 'قلب عمودي',
              onPressed: () => _change(() => st.flipV = !st.flipV),
              icon: const RotatedBox(quarterTurns: 1, child: Icon(Icons.flip))),
          if (widget.targetAspect != null)
            FilterChip(
                label: const Text('قص بنسبة القالب'),
                selected: st.fitAspect != null,
                onSelected: (v) =>
                    _change(() => st.fitAspect = v ? widget.targetAspect : null)),
        ]),
        _slider('تدوير حر / ميلان', st.angle, -45, 45, (x) => st.angle = x),
        _slider('قص من اليسار', st.cropL, 0, 0.45, (x) => st.cropL = x),
        _slider('قص من اليمين', st.cropR, 0, 0.45, (x) => st.cropR = x),
        _slider('قص من الأعلى', st.cropT, 0, 0.45, (x) => st.cropT = x),
        _slider('قص من الأسفل', st.cropB, 0, 0.45, (x) => st.cropB = x),
      ]);

  Widget _perspectiveTab() => Padding(
        padding: const EdgeInsets.all(12),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          const Text('اسحب النقاط الأربع الحمراء إلى زوايا المستمسك في الصورة، ثم اضغط تطبيق.'),
          const SizedBox(height: 8),
          Wrap(spacing: 8, children: [
            FilledButton(
                onPressed: () {
                  _refresh();
                  tabs.animateTo(0);
                },
                child: const Text('تطبيق')),
            OutlinedButton(
                onPressed: () {
                  _change(() => st.corners = null);
                  tabs.animateTo(0);
                },
                child: const Text('إلغاء التصحيح')),
          ]),
        ]),
      );

  Widget _edgesTab() => ListView(padding: const EdgeInsets.symmetric(horizontal: 12), children: [
        const Padding(
            padding: EdgeInsets.symmetric(vertical: 8),
            child: Text('تقويس حواف المستمسك. القيمة صفر تلغيه تماماً.')),
        _slider('درجة التقويس', st.radius, 0, 0.15, (x) => st.radius = x),
      ]);

  // ---------- المعاينة ----------
  Widget _canvas() {
    if (small == null) return const Center(child: CircularProgressIndicator());
    if (tabs.index == 2) {
      return _CornerPicker(
        bytes: small!,
        aspect: smallAspect,
        corners: st.corners ?? [0.05, 0.05, 0.95, 0.05, 0.95, 0.95, 0.05, 0.95],
        onStart: _push,
        onChanged: (c) => setState(() => st.corners = c),
      );
    }
    final bytes = showOriginal ? small! : (preview ?? small!);
    return Container(
      color: const Color(0xFFE0E0E0),
      child: Center(child: Image.memory(bytes, fit: BoxFit.contain, gaplessPlayback: true)),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        leading: IconButton(
            tooltip: 'إلغاء والعودة',
            icon: const Icon(Icons.close),
            onPressed: () => Navigator.pop(context, null)),
        title: const Text('تحرير الصورة'),
        actions: [
          IconButton(tooltip: 'تراجع', onPressed: undo.isEmpty ? null : _doUndo, icon: const Icon(Icons.undo)),
          IconButton(tooltip: 'إعادة', onPressed: redo.isEmpty ? null : _doRedo, icon: const Icon(Icons.redo)),
          IconButton(
              tooltip: 'العودة للأصل',
              onPressed: st.isDefault ? null : () => _change(() => st = EditState()),
              icon: const Icon(Icons.restore)),
          GestureDetector(
            onTapDown: (_) => setState(() => showOriginal = true),
            onTapUp: (_) => setState(() => showOriginal = false),
            onTapCancel: () => setState(() => showOriginal = false),
            child: const Padding(
                padding: EdgeInsets.all(12), child: Icon(Icons.compare)), // اضغط مطولاً: قبل
          ),
          saving
              ? const Padding(
                  padding: EdgeInsets.all(14),
                  child: SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2)))
              : IconButton(tooltip: 'حفظ', onPressed: _save, icon: const Icon(Icons.check)),
        ],
      ),
      body: Column(children: [
        Expanded(child: _canvas()),
        Material(
          elevation: 6,
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            TabBar(controller: tabs, tabs: const [
              Tab(text: 'تحسين'),
              Tab(text: 'تعديل'),
              Tab(text: 'منظور'),
              Tab(text: 'حواف'),
            ]),
            SizedBox(
              height: 240,
              child: TabBarView(
                  controller: tabs,
                  physics: const NeverScrollableScrollPhysics(),
                  children: [_enhanceTab(), _adjustTab(), _perspectiveTab(), _edgesTab()]),
            ),
          ]),
        ),
      ]),
    );
  }
}

/// اختيار زوايا المستند الأربع يدوياً.
class _CornerPicker extends StatelessWidget {
  final Uint8List bytes;
  final double aspect;
  final List<double> corners;
  final VoidCallback onStart;
  final void Function(List<double>) onChanged;
  const _CornerPicker(
      {required this.bytes,
      required this.aspect,
      required this.corners,
      required this.onStart,
      required this.onChanged});

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(builder: (context, c) {
      double w = c.maxWidth, h = w / aspect;
      if (h > c.maxHeight) {
        h = c.maxHeight;
        w = h * aspect;
      }
      final ox = (c.maxWidth - w) / 2, oy = (c.maxHeight - h) / 2;
      return Container(
        color: const Color(0xFFE0E0E0),
        child: Stack(children: [
          Positioned(left: ox, top: oy, width: w, height: h, child: Image.memory(bytes, fit: BoxFit.fill)),
          Positioned.fill(child: IgnorePointer(child: CustomPaint(painter: _Poly(corners, ox, oy, w, h)))),
          for (var i = 0; i < 4; i++)
            Positioned(
              left: ox + corners[i * 2] * w - 18,
              top: oy + corners[i * 2 + 1] * h - 18,
              child: GestureDetector(
                onPanStart: (_) => onStart(),
                onPanUpdate: (d) {
                  final n = List<double>.of(corners);
                  n[i * 2] = (n[i * 2] + d.delta.dx / w).clamp(0.0, 1.0);
                  n[i * 2 + 1] = (n[i * 2 + 1] + d.delta.dy / h).clamp(0.0, 1.0);
                  onChanged(n);
                },
                child: Container(
                  width: 36,
                  height: 36,
                  decoration: BoxDecoration(
                      color: Colors.red.withOpacity(0.35),
                      shape: BoxShape.circle,
                      border: Border.all(color: Colors.red, width: 2)),
                ),
              ),
            ),
        ]),
      );
    });
  }
}

class _Poly extends CustomPainter {
  final List<double> c;
  final double ox, oy, w, h;
  _Poly(this.c, this.ox, this.oy, this.w, this.h);
  @override
  void paint(Canvas canvas, Size size) {
    final path = Path()
      ..moveTo(ox + c[0] * w, oy + c[1] * h)
      ..lineTo(ox + c[2] * w, oy + c[3] * h)
      ..lineTo(ox + c[4] * w, oy + c[5] * h)
      ..lineTo(ox + c[6] * w, oy + c[7] * h)
      ..close();
    canvas.drawPath(
        path,
        Paint()
          ..color = Colors.red
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2);
  }

  @override
  bool shouldRepaint(_Poly o) => true;
}
