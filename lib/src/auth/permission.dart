/// Everything a staff member can be allowed to do. The owner can grant any of
/// these to any user. The owner account itself always has all of them.
///
/// Stored in the DB by *name* (e.g. "stockIn"), so NEVER rename a value once
/// released: add a new one and migrate instead.
enum Permission {
  sell('Make sales'),
  cancelSales('Cancel sales and refund'),
  viewAllSales("See every cashier's sales"),
  manageProducts('Add and edit products'),
  stockIn('Receive stock'),
  adjustStock('Adjust stock (damage, loss, count)'),
  viewStockLevels('View stock levels'),
  viewReports('View reports and metrics'),
  manageUsers('Manage staff and permissions'),
  backupRestore('Back up and restore data');

  const Permission(this.label);

  /// Human-readable text for the permissions screen.
  final String label;
}

/// Ready-made permission sets the owner can start from, then fine-tune per person.
enum RolePreset {
  cashier({Permission.sell, Permission.viewStockLevels}),
  storekeeper({Permission.stockIn, Permission.viewStockLevels, Permission.manageProducts}),
  manager({
    Permission.sell,
    Permission.cancelSales,
    Permission.viewAllSales,
    Permission.manageProducts,
    Permission.stockIn,
    Permission.adjustStock,
    Permission.viewStockLevels,
    Permission.viewReports,
  });

  const RolePreset(this.permissions);
  final Set<Permission> permissions;
}
