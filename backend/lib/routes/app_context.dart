import 'dart:convert';
import 'package:shelf/shelf.dart';
import '../auth/security.dart';
import '../config/app_config.dart';
import '../db/database.dart';
import '../services/accounting_service.dart';
import '../services/excel_service.dart';
import '../services/inventory_service.dart';
import '../services/kpra_service.dart';
import '../services/pos_service.dart';
import '../services/printer_service.dart';
import '../services/realtime_hub.dart';
import '../services/report_service.dart';
import '../services/smart_import_agent.dart';
import '../services/supplier_service.dart';

class AppContext {
  final AppConfig config;
  final Database db;
  final SecurityService security;
  final RealtimeHub hub;
  final AccountingService accounting;
  final InventoryService inventory;
  final KpraService kpra;
  final PrinterService printer;
  final PosService pos;
  final SupplierService suppliers;
  final ExcelService excel;
  final SmartImportAgent smartImport;
  final ReportService reports;

  AppContext._({
    required this.config,
    required this.db,
    required this.security,
    required this.hub,
    required this.accounting,
    required this.inventory,
    required this.kpra,
    required this.printer,
    required this.pos,
    required this.suppliers,
    required this.excel,
    required this.smartImport,
    required this.reports,
  });

  factory AppContext.create(AppConfig config, Database db) {
    final security = SecurityService(
      jwtSecret: config.jwtSecret,
      jwtTtlHours: config.jwtTtlHours,
    );
    final hub = RealtimeHub();
    final accounting = AccountingService(db, security);
    final inventory = InventoryService(db, security, accounting);
    final kpra = KpraService(db, config);
    final printer = PrinterService(db);
    final pos = PosService(
      db: db,
      security: security,
      accounting: accounting,
      inventory: inventory,
      kpra: kpra,
      printer: printer,
      hub: hub,
    );
    final suppliers = SupplierService(db, security, accounting, inventory);
    final excel = ExcelService(db, inventory, suppliers);
    final smartImport = SmartImportAgent(db, security, inventory, suppliers);
    final reports = ReportService(db, inventory);

    return AppContext._(
      config: config,
      db: db,
      security: security,
      hub: hub,
      accounting: accounting,
      inventory: inventory,
      kpra: kpra,
      printer: printer,
      pos: pos,
      suppliers: suppliers,
      excel: excel,
      smartImport: smartImport,
      reports: reports,
    );
  }
}

Response jsonOk(Object data, {int statusCode = 200}) {
  return Response(
    statusCode,
    body: jsonEncode(data),
    headers: {'content-type': 'application/json; charset=utf-8'},
  );
}

Response jsonError(int statusCode, String message, {Map<String, dynamic>? details}) {
  return Response(
    statusCode,
    body: jsonEncode({
      'error': message,
      if (details != null) 'details': details,
    }),
    headers: {'content-type': 'application/json; charset=utf-8'},
  );
}

Future<Map<String, dynamic>> readJsonBody(Request req) async {
  final raw = await req.readAsString();
  if (raw.trim().isEmpty) return {};
  final decoded = jsonDecode(raw);
  if (decoded is Map<String, dynamic>) return decoded;
  throw const ApiException(400, 'Expected JSON object body.');
}

AuthUser authenticate(Request req, SecurityService security) {
  // The auth middleware already checked the account is active and attached the
  // current permissions; fall back to the bare token for direct handler use.
  final attached = req.context['authUser'];
  if (attached is AuthUser) return attached;
  final authHeader = req.headers['authorization'] ?? req.headers['Authorization'] ?? '';
  if (!authHeader.startsWith('Bearer ')) {
    throw const ApiException(401, 'Missing Authorization Bearer token.');
  }
  final token = authHeader.substring(7).trim();
  return security.verifyToken(token);
}
