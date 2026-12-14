import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../data/database.dart';
import '../data/database_provider.dart';
import 'inventory_service.dart';

final inventoryServiceProvider = Provider<InventoryService>(
  (ref) => InventoryService(ref.watch(appDatabaseProvider)),
);

final taxClassesProvider = StreamProvider<List<TaxClass>>(
  (ref) => ref.watch(inventoryServiceProvider).watchTaxClasses(),
);
