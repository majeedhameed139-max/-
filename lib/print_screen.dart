import 'dart:io';
import 'package:flutter/material.dart';
import 'package:pdf/pdf.dart';
import 'package:printing/printing.dart';
import 'models.dart';
import 'output.dart';

class PrintScreen extends StatefulWidget {
  final List<PageItem> items;
  final bool landscape;
  final double margin;
  final PrintOptions options;
  const PrintScreen(
      {super.key, required this.items, required this.landscape, required this.margin, required this.options});
  @override
  State<PrintScreen> createState() => _PrintScreenState();
}

class _PrintScreenState extends State<PrintScreen> {
  late PrintOptions opt = widget.options;
  List<Printer> printers = [];
  Printer? printer;
  bool get hasBack => widget.items.any((i) => i.back);
  bool get desktop => Platform.isWindows || Platform.isMacOS || Platform.isLinux;

  @override
  void initState() {
    super.initState();
    if (desktop) {
      Printing.listPrinters().then((l) {
        if (!mounted) return;
        setState(() {
          printers = l;
          printer = l.where((p) => p.isDefault).firstOrNull ?? l.firstOrNull;
        });
      });
    }
  }

  PdfPageFormat get _fmt => PdfPageFormat(
      (widget.landscape ? 297 : 210) * PdfPageFormat.mm, (widget.landscape ? 210 : 297) * PdfPageFormat.mm,
      marginAll: 0);

  Future<bool> _checkArea() async {
    final bad = outOfPrintable(widget.items, widget.landscape, widget.margin);
    if (bad.isEmpty) return true;
    final ok = await showDialog<bool>(
      context: context,
      builder: (_) => AlertDialog(
        title: const Text('تنبيه: خارج منطقة الطباعة'),
        content: Text(
            '${bad.length} من العناصر تتجاوز هامش الطباعة (${widget.margin} ملم). قد تقصّ الطابعة جزءاً منها. لن يتم تصغير أي شيء تلقائياً.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('رجوع للتعديل')),
          FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('طباعة على أي حال')),
        ],
      ),
    );
    return ok == true;
  }

  Future<void> _send(int? only, String name) async {
    Future<dynamic> build(PdfPageFormat _) =>
        buildPdf(items: widget.items, landscape: widget.landscape, opt: opt, only: only);
    if (desktop && printer != null) {
      await Printing.directPrintPdf(
          printer: printer!, name: name, format: _fmt, usePrinterSettings: false, onLayout: (f) async => await build(f));
    } else {
      await Printing.layoutPdf(
          name: name, format: _fmt, usePrinterSettings: false, onLayout: (f) async => await build(f));
    }
  }

  Future<void> _printAuto() async {
    if (!await _checkArea()) return;
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(hasBack
            ? 'في نافذة الطباعة فعّل (الطباعة على الوجهين) واختر ${opt.flip == FlipEdge.longEdge ? "الحافة الطويلة" : "الحافة القصيرة"}، والمقياس 100%.'
            : 'اختر المقياس 100% (بدون ملاءمة الصفحة) في نافذة الطباعة.')));
    await _send(null, 'mustamsakat');
  }

  Future<void> _printManual() async {
    if (!await _checkArea()) return;
    await _send(0, 'mustamsakat-front');
    if (!mounted) return;
    final long = opt.flip == FlipEdge.longEdge;
    final go = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (_) => AlertDialog(
        title: const Text('أعد إدخال الورقة'),
        content: Text(
            '1) انتظر حتى تخرج الورقة بالكامل وتجف.\n'
            '2) أعد وضعها في الدرج وجه الطباعة الأول للأعلى أو للأسفل حسب طابعتك (جرّب أولاً على ورقة مسودة وضع عليها علامة).\n'
            '3) اقلبها ${long ? "كصفحة كتاب (حول الحافة الطويلة)" : "كتقويمٍ معلّق (حول الحافة القصيرة)"} دون تدويرها.\n'
            '4) اضغط متابعة لطباعة الوجه الخلفي.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('إيقاف')),
          FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('متابعة')),
        ],
      ),
    );
    if (go == true) await _send(1, 'mustamsakat-back');
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('معاينة وطباعة')),
      body: Column(children: [
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12),
          child: Wrap(spacing: 8, runSpacing: 4, crossAxisAlignment: WrapCrossAlignment.center, children: [
            SegmentedButton<FlipEdge>(
              segments: const [
                ButtonSegment(value: FlipEdge.longEdge, label: Text('قلب الحافة الطويلة')),
                ButtonSegment(value: FlipEdge.shortEdge, label: Text('الحافة القصيرة')),
              ],
              selected: {opt.flip},
              onSelectionChanged: (s) => setState(() => opt.flip = s.first),
            ),
            FilterChip(
                label: const Text('محاذاة الخلفي خلف الأمامي'),
                selected: opt.autoMirror,
                onSelected: (v) => setState(() => opt.autoMirror = v)),
            FilterChip(
                label: const Text('أبيض وأسود'),
                selected: opt.bw,
                onSelected: (v) => setState(() => opt.bw = v)),
            if (desktop && printers.isNotEmpty)
              DropdownButton<Printer>(
                value: printer,
                items: [for (final p in printers) DropdownMenuItem(value: p, child: Text(p.name))],
                onChanged: (p) => setState(() => printer = p),
              ),
          ]),
        ),
        Expanded(
          child: PdfPreview(
            key: ValueKey('${opt.flip}${opt.autoMirror}${opt.bw}${widget.items.length}'),
            build: (_) => buildPdf(items: widget.items, landscape: widget.landscape, opt: opt),
            allowPrinting: false,
            allowSharing: false,
            canChangePageFormat: false,
            canChangeOrientation: false,
            canDebug: false,
            useActions: false,
            initialPageFormat: _fmt,
          ),
        ),
        SafeArea(
          child: Padding(
            padding: const EdgeInsets.all(8),
            child: Row(children: [
              Expanded(
                  child: FilledButton.icon(
                      onPressed: _printAuto,
                      icon: const Icon(Icons.print),
                      label: Text(hasBack ? 'طباعة (مزدوجة تلقائية)' : 'طباعة'))),
              if (hasBack) ...[
                const SizedBox(width: 8),
                Expanded(
                    child: OutlinedButton.icon(
                        onPressed: _printManual,
                        icon: const Icon(Icons.flip),
                        label: const Text('طباعة يدوية بوجهين'))),
              ],
            ]),
          ),
        ),
      ]),
    );
  }
}
