import 'package:duka_pos/src/auth/auth_service.dart';
import 'package:duka_pos/src/auth/session.dart';
import 'package:duka_pos/src/core/money.dart';
import 'package:duka_pos/src/core/quantity.dart';
import 'package:duka_pos/src/data/database.dart';
import 'package:duka_pos/src/inventory/inventory_service.dart';

import 'fakes.dart';

/// Adds "Bulb 9W" (KES 150, barcode 6001111000017, reorder at 5, 3 in stock) and
/// "Socket double" (KES 350, barcode 6002222000014, no stock), as the owner.
/// Returns the bulb's id.
Future<int> seedBulb(AppDatabase db, int ownerId) async {
  final inv = InventoryService(db);
  final user = await (db.select(db.users)..where((u) => u.id.equals(ownerId))).getSingle();
  final owner = Session(user: user, permissions: await AuthService(db, const FakePinHasher()).permissionsOf(user));
  final id = await inv.createProduct(
    owner,
    ProductInput(
      name: 'Bulb 9W',
      taxClassId: (await inv.defaultTaxClass()).id,
      sellPrice: Money.shillings(150),
      reorderLevel: Quantity.units(5),
      barcodes: ['6001111000017'],
    ),
  );
  await inv.stockIn(owner, id, Quantity.units(3));
  await inv.createProduct(
    owner,
    ProductInput(
      name: 'Socket double',
      taxClassId: (await inv.defaultTaxClass()).id,
      sellPrice: Money.shillings(350),
      barcodes: ['6002222000014'],
    ),
  );
  return id;
}
