import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../auth/session.dart';
import '../core/quantity.dart';
import '../data/database_provider.dart';
import '../inventory/inventory_service.dart';
import 'sales_service.dart';

final salesServiceProvider = Provider<SalesService>((ref) => SalesService(ref.watch(appDatabaseProvider)));

/// The sale being built on the Sell screen.
///
/// Kept in a provider (not inside the screen) so stepping out to look something
/// up doesn't lose the cart. `build()` watches the session, so locking the till
/// or switching cashier starts an empty cart.
class CartNotifier extends Notifier<Cart> {
  @override
  Cart build() {
    ref.watch(sessionProvider.select((s) => s?.user.id));
    return const Cart();
  }

  void add(ProductView product) => state = state.add(product);
  void setQuantity(int productId, Quantity quantity) => state = state.setQuantity(productId, quantity);
  void remove(int productId) => state = state.remove(productId);
  void clear() => state = const Cart();
}

final cartProvider = NotifierProvider<CartNotifier, Cart>(CartNotifier.new);

/// Sales of one calendar day (local time), newest first: only the logged-in
/// person's own, unless they may see everyone's.
final salesOfDayProvider = StreamProvider.autoDispose.family<List<SaleSummary>, DateTime>((ref, day) {
  final session = ref.watch(sessionProvider);
  if (session == null) return Stream.value(const []);
  final from = DateTime(day.year, day.month, day.day);
  return ref
      .watch(salesServiceProvider)
      .watchSales(session, from: from, to: DateTime(day.year, day.month, day.day + 1));
});

final saleProvider = StreamProvider.autoDispose.family<SaleView?, int>((ref, id) {
  final session = ref.watch(sessionProvider);
  if (session == null) return Stream.value(null);
  return ref.watch(salesServiceProvider).watchSale(session, id);
});
