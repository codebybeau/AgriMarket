import 'dart:async';
import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

typedef CartMap = Map<String, dynamic>;

class CartProvider extends ChangeNotifier {
  CartProvider({SupabaseClient? client})
      : _client = client ?? Supabase.instance.client {
    unawaited(loadCart());

    _authSubscription = _client.auth.onAuthStateChange.listen((data) {
      if (data.event == AuthChangeEvent.signedOut || data.session == null) {
        clearCart();
      } else if (data.event == AuthChangeEvent.signedIn ||
          data.event == AuthChangeEvent.initialSession) {
        unawaited(loadCart());
      }
    });
  }

  final SupabaseClient _client;
  StreamSubscription<AuthState>? _authSubscription;

  final List<CartMap> _cartShops = [];
  bool _isLoading = false;
  String? _errorMessage;

  List<CartMap> get cartShops => _cartShops;
  bool get isLoading => _isLoading;
  String? get errorMessage => _errorMessage;

  //
  // CLEAR CART FROM MEMORY (ON LOGOUT)
  //
  void clearCart() {
    _cartShops.clear();
    _errorMessage = null;
    _isLoading = false;
    notifyListeners();
  }

  //
  // LOAD CART FROM SUPABASE
  //
  Future<void> loadCart() async {
    final user = _client.auth.currentUser;
    if (user == null) {
      clearCart();
      return;
    }

    _isLoading = true;
    _errorMessage = null;
    notifyListeners();

    try {
      final cartResponse = await _client
          .from('cart_items')
          .select('id, user_id, product_id, quantity, created_at')
          .eq('user_id', user.id)
          .order('created_at', ascending: false);

      final cartRows = List<CartMap>.from(
        cartResponse.map((row) => CartMap.from(row)),
      );

      if (cartRows.isEmpty) {
        _cartShops.clear();
        _isLoading = false;
        notifyListeners();
        return;
      }

      final productIds = cartRows
          .map((row) => row['product_id'])
          .where((id) => id != null)
          .toSet()
          .toList();

      final productResponse = await _client
          .from('products')
          .select(
            'id, seller_id, name, price, stock_quantity, unit_id, '
            'category_id, description, delivery_details, is_organic, status',
          )
          .inFilter('id', productIds)
          .eq('status', 'active');

      final products = List<CartMap>.from(
        productResponse.map((row) => CartMap.from(row)),
      );

      final productById = <int, CartMap>{};
      for (final product in products) {
        final id = _toInt(product['id']);
        if (id != null) {
          productById[id] = product;
        }
      }

      final activeProductIds = productById.keys.toList();
      if (activeProductIds.isEmpty) {
        _cartShops.clear();
        _isLoading = false;
        notifyListeners();
        return;
      }

      final imageResponse = await _client
          .from('product_images')
          .select('product_id, image_url, display_order')
          .inFilter('product_id', activeProductIds)
          .order('display_order', ascending: true);

      final imageByProductId = <int, String>{};
      for (final image in imageResponse) {
        final id = _toInt(image['product_id']);
        final url = image['image_url']?.toString();
        if (id != null && url != null && url.isNotEmpty) {
          imageByProductId.putIfAbsent(id, () => url);
        }
      }

      final unitIds = products
          .map((product) => product['unit_id'])
          .where((id) => id != null)
          .toSet()
          .toList();

      final unitNameById = <dynamic, String>{};
      if (unitIds.isNotEmpty) {
        final unitResponse = await _client
            .from('units')
            .select('id, name')
            .inFilter('id', unitIds);

        for (final unit in unitResponse) {
          unitNameById[unit['id']] = unit['name']?.toString() ?? 'unit';
        }
      }

      final sellerIds = products
          .map((product) => product['seller_id'])
          .where((id) => id != null)
          .toSet()
          .toList();

      final farmerById = <String, CartMap>{};
      if (sellerIds.isNotEmpty) {
        final farmerResponse = await _client
            .from('farmer_profiles')
            .select('user_id, full_name, farm_name, farm_origin, avatar_url')
            .inFilter('user_id', sellerIds);

        for (final farmer in farmerResponse) {
          final id = farmer['user_id']?.toString();
          if (id != null) {
            farmerById[id] = CartMap.from(farmer);
          }
        }
      }

      _cartShops.clear();
      final shopBySellerId = <String, CartMap>{};

      for (final row in cartRows) {
        final productId = _toInt(row['product_id']);
        final cartItemId = _toInt(row['id']);
        if (productId == null || cartItemId == null) continue;

        final product = productById[productId];
        if (product == null) continue;

        final sellerId = product['seller_id']?.toString();
        if (sellerId == null) continue;

        final farmer = farmerById[sellerId] ?? {};
        final farmName =
            farmer['farm_name']?.toString().trim().isNotEmpty == true
                ? farmer['farm_name'].toString()
                : farmer['full_name']?.toString() ?? 'Farmer';

        final shop = shopBySellerId.putIfAbsent(sellerId, () {
          final newShop = CartMap.from({
            'shopName': farmName,
            'sellerId': sellerId,
            'isMall': false,
            'isPreferred': false,
            'selected': false,
            'items': <CartMap>[],
          });
          _cartShops.add(newShop);
          return newShop;
        });

        final unitId = product['unit_id'];
        final stock = _toInt(product['stock_quantity']) ?? 0;

        final item = CartMap.from({
          'id': cartItemId.toString(),
          'cartItemId': cartItemId,
          'productId': productId,
          'sellerId': sellerId,
          'name': product['name']?.toString() ?? 'Product',
          'price': _toDouble(product['price']),
          'quantity': _toInt(row['quantity']) ?? 1,
          'stock_quantity': stock,
          'variant': unitNameById[unitId] ?? 'unit',
          'image': imageByProductId[productId] ?? '',
          'badge': product['is_organic'] == true ? 'Organic' : null,
          'selected': false,
          'description': product['description'],
          'delivery_details': product['delivery_details'],
          'farmName': farmName,
          'farmOrigin': farmer['farm_origin'],
          'farmerAvatar': farmer['avatar_url'],
        });

        (shop['items'] as List<CartMap>).add(item);
      }

      _isLoading = false;
      notifyListeners();
    } catch (error) {
      _isLoading = false;
      _errorMessage = error.toString();
      debugPrint('Load cart error: $error');
      notifyListeners();
    }
  }

  //
  // ADD PRODUCT TO CART
  //
  Future<bool> addToCart({
    required String name,
    required double price,
    int? productId,
    String? sellerId,
    String? variant,
    String? image,
    String? shopName,
    bool isMall = false,
    bool isPreferred = false,
  }) async {
    final user = _client.auth.currentUser;
    if (user == null) return false;

    if (productId == null || sellerId == null) {
      debugPrint(
        'Cannot add demo product. A real productId and sellerId are required.',
      );
      return false;
    }

    try {
      final productResponse = await _client
          .from('products')
          .select('id, seller_id, name, price, stock_quantity, status')
          .eq('id', productId)
          .eq('seller_id', sellerId)
          .maybeSingle();

      if (productResponse == null ||
          productResponse['status']?.toString().toLowerCase() != 'active') {
        return false;
      }

      final stock = _toInt(productResponse['stock_quantity']) ?? 0;
      if (stock <= 0) return false;

      final existingResponse = await _client
          .from('cart_items')
          .select('id, quantity')
          .eq('user_id', user.id)
          .eq('product_id', productId)
          .maybeSingle();

      if (existingResponse != null) {
        final cartItemId = _toInt(existingResponse['id']);
        final currentQuantity = _toInt(existingResponse['quantity']) ?? 0;
        final newQuantity = currentQuantity + 1;

        if (newQuantity > stock) return false;
        if (cartItemId == null) return false;

        await _client
            .from('cart_items')
            .update({'quantity': newQuantity})
            .eq('id', cartItemId)
            .eq('user_id', user.id);
      } else {
        await _client.from('cart_items').insert({
          'user_id': user.id,
          'product_id': productId,
          'quantity': 1,
        });
      }

      await loadCart();
      return true;
    } catch (error) {
      debugPrint('Add to cart error: $error');
      return false;
    }
  }

  //
  // CART TOTALS
  //
  int get totalCartCount {
    int total = 0;
    for (final shop in _cartShops) {
      for (final item in (shop['items'] as List)) {
        total += _toInt(item['quantity']) ?? 0;
      }
    }
    return total;
  }

  double get totalPrice {
    double total = 0;
    for (final shop in _cartShops) {
      for (final item in (shop['items'] as List)) {
        if (item['selected'] == true) {
          total += _toDouble(item['price']) * (_toInt(item['quantity']) ?? 0);
        }
      }
    }
    return total;
  }

  int get selectedCount {
    int count = 0;
    for (final shop in _cartShops) {
      for (final item in (shop['items'] as List)) {
        if (item['selected'] == true) {
          count += _toInt(item['quantity']) ?? 0;
        }
      }
    }
    return count;
  }

  bool get isAllSelected {
    if (_cartShops.isEmpty) return false;
    for (final shop in _cartShops) {
      for (final item in (shop['items'] as List)) {
        if (item['selected'] != true) return false;
      }
    }
    return true;
  }

  //
  // SELECTION METHODS
  //
  void toggleSelectAll(bool? val) {
    final newValue = val ?? false;
    for (final shop in _cartShops) {
      shop['selected'] = newValue;
      for (final item in (shop['items'] as List)) {
        item['selected'] = newValue;
      }
    }
    notifyListeners();
  }

  void toggleShopSelect(CartMap shop, bool? val) {
    final newValue = val ?? false;
    shop['selected'] = newValue;
    for (final item in (shop['items'] as List)) {
      item['selected'] = newValue;
    }
    notifyListeners();
  }

  void toggleItemSelect(
    CartMap shop,
    CartMap item,
    bool? val,
  ) {
    item['selected'] = val ?? false;
    shop['selected'] = (shop['items'] as List).every(
      (item) => item['selected'] == true,
    );
    notifyListeners();
  }

  //
  // UPDATE QUANTITY
  //
  Future<bool> updateQuantity(
    CartMap shop,
    CartMap item,
    int delta,
  ) async {
    final itemIndex = (shop['items'] as List).indexOf(item);
    if (itemIndex == -1) return false;

    final currentQuantity = _toInt(item['quantity']) ?? 1;
    final newQuantity = currentQuantity + delta;

    if (newQuantity < 1) {
      return removeItem(shop, item);
    }

    final stock = _toInt(item['stock_quantity']) ?? 0;
    if (newQuantity > stock) return false;

    final cartItemId = _toInt(item['cartItemId']);
    final user = _client.auth.currentUser;
    if (cartItemId == null || user == null) return false;

    try {
      await _client
          .from('cart_items')
          .update({'quantity': newQuantity})
          .eq('id', cartItemId)
          .eq('user_id', user.id);

      item['quantity'] = newQuantity;
      shop['selected'] = (shop['items'] as List).every(
        (cartItem) => cartItem['selected'] == true,
      );
      notifyListeners();
      return true;
    } catch (error) {
      debugPrint('Update cart quantity error: $error');
      return false;
    }
  }

  //
  // REMOVE ITEM
  //
  Future<bool> removeItem(
    CartMap shop,
    CartMap item,
  ) async {
    final cartItemId = _toInt(item['cartItemId']);
    final user = _client.auth.currentUser;
    if (cartItemId == null || user == null) return false;

    try {
      await _client
          .from('cart_items')
          .delete()
          .eq('id', cartItemId)
          .eq('user_id', user.id);

      (shop['items'] as List).remove(item);
      if ((shop['items'] as List).isEmpty) {
        _cartShops.remove(shop);
      } else {
        shop['selected'] = (shop['items'] as List).every(
          (cartItem) => cartItem['selected'] == true,
        );
      }
      notifyListeners();
      return true;
    } catch (error) {
      debugPrint('Remove cart item error: $error');
      return false;
    }
  }

  //
  // CHECKOUT ITEMS
  //
  List<CartMap> getSelectedCheckoutItems() {
    final selectedItems = <CartMap>[];
    for (final shop in _cartShops) {
      for (final item in (shop['items'] as List)) {
        if (item['selected'] == true) {
          selectedItems.add(CartMap.from({
            ...CartMap.from(item),
            'shopName': shop['shopName'],
            'sellerId': shop['sellerId'],
          }));
        }
      }
    }
    return selectedItems;
  }

  //
  // REMOVE PURCHASED ITEMS AFTER SUCCESSFUL CHECKOUT
  //
  Future<bool> removePurchasedItems(List<int> cartItemIds) async {
    final user = _client.auth.currentUser;
    if (user == null || cartItemIds.isEmpty) {
      return false;
    }

    final uniqueIds = cartItemIds.toSet().toList();

    try {
      final deletedRows = await _client
          .from('cart_items')
          .delete()
          .eq('user_id', user.id)
          .inFilter('id', uniqueIds)
          .select('id');

      final deletedIds = deletedRows
          .map((row) => _toInt(row['id']))
          .whereType<int>()
          .toSet();

      await loadCart();
      return uniqueIds.every((id) => deletedIds.contains(id));
    } catch (error) {
      debugPrint('Remove purchased cart items error: $error');
      await loadCart();
      return false;
    }
  }

  //
  // HELPER METHODS
  //
  int? _toInt(dynamic value) {
    if (value is int) return value;
    if (value is num) return value.toInt();
    return int.tryParse(value?.toString() ?? '');
  }

  double _toDouble(dynamic value) {
    if (value is num) return value.toDouble();
    return double.tryParse(value?.toString() ?? '') ?? 0;
  }

  @override
  void dispose() {
    _authSubscription?.cancel();
    super.dispose();
  }
}