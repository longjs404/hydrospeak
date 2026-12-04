import 'package:material_ui/material_ui.dart';
import 'package:mobile_scanner/mobile_scanner.dart';

import '../core/connection.dart';

/// 扫 Hub 窗口上的二维码，返回连接码文本。
class ScanCodePage extends StatefulWidget {
  const ScanCodePage({super.key});

  @override
  State<ScanCodePage> createState() => _ScanCodePageState();
}

class _ScanCodePageState extends State<ScanCodePage> {
  final controller = MobileScannerController(formats: const [BarcodeFormat.qrCode]);
  bool done = false;
  String hint = '对准 Hub 窗口上“显示二维码”弹出的二维码';

  void _onDetect(BarcodeCapture capture) {
    if (done) return;
    for (final b in capture.barcodes) {
      final v = b.rawValue ?? '';
      if (ConnectionCode.looksLike(v)) {
        done = true;
        Navigator.pop(context, v);
        return;
      }
    }
    if (capture.barcodes.isNotEmpty) setState(() => hint = '这不是 HydroSpeak 的二维码');
  }

  @override
  void dispose() {
    controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: const Text('扫码连接 Hub')),
        body: Stack(children: [
          MobileScanner(
            controller: controller,
            onDetect: _onDetect,
            errorBuilder: (context, error) => Center(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Text('打不开相机：${error.errorDetails?.message ?? error.errorCode.name}\n'
                    '请在系统设置里允许 HydroSpeak 使用相机，或者改用“粘贴连接码”。'),
              ),
            ),
          ),
          Align(
            alignment: Alignment.bottomCenter,
            child: Container(
              margin: const EdgeInsets.all(24),
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
              decoration: BoxDecoration(color: Colors.black54, borderRadius: BorderRadius.circular(8)),
              child: Text(hint, style: const TextStyle(color: Colors.white)),
            ),
          ),
        ]),
      );
}
