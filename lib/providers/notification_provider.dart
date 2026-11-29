import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

class AppNotification {
  final String id;
  final String title;
  final String message;
  final String category; // 'Orders' or 'Updates'
  final DateTime createdAt;
  bool isRead;

  AppNotification({
    required this.id,
    required this.title,
    required this.message,
    this.category = 'Orders',
    required this.createdAt,
    this.isRead = false,
  });
}

class NotificationProvider extends ChangeNotifier {
  NotificationProvider() {
    _initAuthListener();
  }

  final SupabaseClient _supabase = Supabase.instance.client;
  StreamSubscription<AuthState>? _authSubscription;
  RealtimeChannel? _ordersChannel;

  final List<AppNotification> _notifications = [];
  final Map<String, String> _lastKnownOrderStatuses = {};

  List<AppNotification> get notifications => List.unmodifiable(_notifications);

  int get unreadCount =>
      _notifications.where((notification) => !notification.isRead).length;

  void _initAuthListener() {
    final currentUser = _supabase.auth.currentUser;
    if (currentUser != null) {
      _subscribeToOrderUpdates(currentUser.id);
    }

    _authSubscription = _supabase.auth.onAuthStateChange.listen((data) {
      if (data.event == AuthChangeEvent.signedOut || data.session == null) {
        _unsubscribeFromOrders();
        clearNotifications();
      } else if (data.event == AuthChangeEvent.signedIn ||
          data.event == AuthChangeEvent.initialSession) {
        final userId = data.session?.user.id;
        if (userId != null) {
          _subscribeToOrderUpdates(userId);
        }
      }
    });
  }

  void _subscribeToOrderUpdates(String userId) {
    _unsubscribeFromOrders();

    // Seed initial statuses silently so existing orders don't spam on login
    _supabase
        .from('orders')
        .select('id, order_number, status')
        .eq('buyer_id', userId)
        .then((rows) {
          for (final row in rows) {
            final id = row['id']?.toString();
            final status = row['status']?.toString();
            if (id != null && status != null) {
              _lastKnownOrderStatuses[id] = status;
            }
          }
        })
        .catchError((_) {});

    // Listen for real-time order status changes (e.g., seller confirms/ships)
    _ordersChannel = _supabase
        .channel('public:orders:buyer_$userId')
        .onPostgresChanges(
          event: PostgresChangeEvent.update,
          schema: 'public',
          table: 'orders',
          filter: PostgresChangeFilter(
            type: PostgresChangeFilterType.eq,
            column: 'buyer_id',
            value: userId,
          ),
          callback: (payload) {
            final newRow = payload.newRecord;
            final orderId = newRow['id']?.toString();
            final newStatus = newRow['status']?.toString() ?? '';
            final orderCode =
                newRow['order_number']?.toString() ?? '#$orderId';

            if (orderId == null || newStatus.isEmpty) return;
            final previousStatus = _lastKnownOrderStatuses[orderId];
            if (previousStatus == newStatus) return;

            _lastKnownOrderStatuses[orderId] = newStatus;
            _createOrderStatusNotification(orderCode, newStatus);
          },
        )
        .subscribe();
  }

  void _createOrderStatusNotification(String orderCode, String status) {
    final normalized = status.toLowerCase();
    String title = 'Order Update';
    String message = 'Your order $orderCode status is now $status.';

    if (normalized == 'confirmed') {
      title = 'Order Confirmed';
      message = 'Your order $orderCode has been approved by the seller.';
    } else if (normalized == 'to ship' || normalized == 'shipped') {
      title = 'Order Shipped';
      message = 'Your order $orderCode is on the way!';
    } else if (normalized == 'completed' || normalized == 'delivered') {
      title = 'Order Completed';
      message = 'Your order $orderCode has been delivered. Thank you!';
    } else if (normalized == 'cancelled') {
      title = 'Order Cancelled';
      message = 'Your order $orderCode has been cancelled.';
    }

    addNotification(title: title, message: message, category: 'Orders');
  }

  void _unsubscribeFromOrders() {
    if (_ordersChannel != null) {
      _supabase.removeChannel(_ordersChannel!);
      _ordersChannel = null;
    }
    _lastKnownOrderStatuses.clear();
  }

  void addNotification({
    required String title,
    required String message,
    String category = 'Orders',
  }) {
    final notification = AppNotification(
      id: DateTime.now().microsecondsSinceEpoch.toString(),
      title: title,
      message: message,
      category: category,
      createdAt: DateTime.now(),
    );
    _notifications.insert(0, notification);
    notifyListeners();
  }

  void markAsRead(String id) {
    final index = _notifications.indexWhere((n) => n.id == id);
    if (index != -1) {
      _notifications[index].isRead = true;
      notifyListeners();
    }
  }

  void markAllAsRead() {
    for (final notification in _notifications) {
      notification.isRead = true;
    }
    notifyListeners();
  }

  void removeNotification(String id) {
    _notifications.removeWhere((notification) => notification.id == id);
    notifyListeners();
  }

  void clearNotifications() {
    _notifications.clear();
    notifyListeners();
  }

  @override
  void dispose() {
    _unsubscribeFromOrders();
    _authSubscription?.cancel();
    super.dispose();
  }
}