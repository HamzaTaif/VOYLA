import 'dart:convert';
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import '../state/app_state.dart';
import '../theme/viola_theme.dart';
import '../widgets/common_widgets.dart';

/// Captures silent PNG screenshots of the live Viola UI via a global [RepaintBoundary]
/// whenever a suspicious security event occurs (failed PIN/login burst, unauthorized
/// post-KOT violation, high-value bill tamper attempt, safe withdrawal attempt, etc.)
/// and uploads them to the tamper-evident Security Center (`POST /api/security/incidents`).
class SecurityCaptureService {
  SecurityCaptureService._();
  static final SecurityCaptureService instance = SecurityCaptureService._();

  final GlobalKey captureKey = GlobalKey();

  Future<String?> captureScreenBase64() async {
    try {
      final ctx = captureKey.currentContext;
      if (ctx == null) return null;
      final boundary = ctx.findRenderObject() as RenderRepaintBoundary?;
      if (boundary == null) return null;
      final image = await boundary.toImage(pixelRatio: 1.0);
      final byteData = await image.toByteData(format: ui.ImageByteFormat.png);
      image.dispose();
      if (byteData == null) return null;
      return base64Encode(byteData.buffer.asUint8List());
    } catch (_) {
      return null;
    }
  }

  /// Silently captures a screenshot and logs a tamper-evident incident on the backend.
  Future<void> captureAndReport({
    required ViolaAppState state,
    required String incidentType,
    required String title,
    String description = '',
    String severity = 'high',
    String routeName = '',
    String entityType = '',
    String entityId = '',
    int amountPaisa = 0,
    Map<String, dynamic>? metadata,
  }) async {
    try {
      final shot = await captureScreenBase64();
      await state.api.post('/api/security/incidents', {
        'branch_id': state.activeBranchId,
        'incident_type': incidentType,
        'severity': severity,
        'title': title,
        'description': description,
        'route_name': routeName,
        'entity_type': entityType,
        'entity_id': entityId,
        'amount_paisa': amountPaisa,
        'metadata': metadata ?? {},
        if (shot != null) 'screenshot_base64': shot,
      });
    } catch (_) {
      // Never crash the POS if offline during background security telemetry
    }
  }

  /// Prompts for the High-Value Bill / Sensitive Access PIN (e.g. tables >= PKR 12,000).
  /// On invalid PIN, automatically captures a suspicious screenshot and alerts the Owner!
  Future<bool> requestHighValuePin({
    required BuildContext context,
    required ViolaAppState state,
    required String reasonLabel,
    String entityType = 'order',
    String entityId = '',
    int? orderId,
    int amountPaisa = 0,
  }) async {
    final pinCtrl = TextEditingController();
    String? err;
    var verifying = false;

    final verified = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (dCtx) => StatefulBuilder(
        builder: (dCtx, setModal) => AlertDialog(
          title: Row(
            children: const [
              Icon(Icons.lock_outline, color: ViolaColors.warning),
              SizedBox(width: 8),
              Expanded(child: Text('Security PIN Required')),
            ],
          ),
          content: SizedBox(
            width: 380,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  reasonLabel,
                  style: ViolaType.body14.copyWith(color: ViolaColors.muted),
                ),
                if (amountPaisa > 0) ...[
                  const SizedBox(height: ViolaSpace.s8),
                  Container(
                    padding: const EdgeInsets.all(ViolaSpace.s12),
                    decoration: BoxDecoration(
                      color: ViolaColors.warningBg,
                      borderRadius: BorderRadius.circular(ViolaRadius.sm),
                      border: Border.all(color: ViolaColors.warningBorder),
                    ),
                    child: Text(
                      'Protected amount: ${formatPkr(amountPaisa)}',
                      style: ViolaType.body14Bold.copyWith(color: ViolaColors.warning),
                    ),
                  ),
                ],
                const SizedBox(height: ViolaSpace.s12),
                TextField(
                  controller: pinCtrl,
                  obscureText: true,
                  autofocus: true,
                  keyboardType: TextInputType.number,
                  decoration: InputDecoration(
                    labelText: 'Security / Owner Approval PIN',
                    errorText: err,
                  ),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: verifying ? null : () => Navigator.pop(dCtx, false),
              child: const Text('Cancel'),
            ),
            ElevatedButton(
              onPressed: verifying
                  ? null
                  : () async {
                      if (pinCtrl.text.trim().isEmpty) {
                        setModal(() => err = 'Enter PIN to continue.');
                        return;
                      }
                      setModal(() {
                        verifying = true;
                        err = null;
                      });
                      try {
                        await state.api.post('/api/security/verify-high-value-pin', {
                          'pin': pinCtrl.text.trim(),
                          'entity_type': entityType,
                          'entity_id': entityId,
                          if (orderId != null) 'order_id': orderId,
                          'amount_paisa': amountPaisa,
                        });
                        if (dCtx.mounted) Navigator.pop(dCtx, true);
                      } catch (e) {
                        // Automatically capture screenshot on invalid high-value PIN!
                        await captureAndReport(
                          state: state,
                          incidentType: 'high_value_bill_access',
                          severity: 'high',
                          title: 'Invalid High-Value Security PIN',
                          description: 'Failed PIN entry for $reasonLabel ($entityType #$entityId).',
                          entityType: entityType,
                          entityId: entityId,
                          amountPaisa: amountPaisa,
                        );
                        setModal(() {
                          verifying = false;
                          err = e.toString();
                        });
                      }
                    },
              child: Text(verifying ? 'Checking...' : 'Verify PIN'),
            ),
          ],
        ),
      ),
    );
    pinCtrl.dispose();
    return verified == true;
  }
}
