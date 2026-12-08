import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../models/credit_card.dart';
import '../models/emi.dart';
import '../models/transaction.dart';

/// Local persistence layer backed by SharedPreferences.
///
/// Decoded lists are cached in memory so repeated reads don't re-parse JSON.
/// Getters return fresh list copies, so callers may mutate them freely.
class StorageService {
  static const String _kCardsKey = 'cardpulse_cards';
  static const String _kTxKey = 'cardpulse_transactions';
  static const String _kEmisKey = 'cardpulse_emis';
  static const String _kDeletedTxKey = 'cardpulse_deleted_tx_ids';
  static const String _kDismissedNotifsKey = 'cardpulse_dismissed_notifs';
  static const String _kAutoReadSmsKey = 'cardpulse_auto_read_sms';
  static const String _kAlertThresholdKey = 'cardpulse_alert_threshold';
  static const String _kCycleResetAlertKey = 'cardpulse_cycle_reset_alert';

  /// Upper bound for the "deleted transactions" tombstone list so it can't grow forever.
  static const int _kMaxDeletedEntries = 2000;

  SharedPreferences? _prefs;

  List<CreditCard>? _cardsCache;
  List<TransactionItem>? _txCache;
  List<EmiItem>? _emisCache;

  Future<void> init() async {
    _prefs = await SharedPreferences.getInstance();
  }

  void _invalidateCaches() {
    _cardsCache = null;
    _txCache = null;
    _emisCache = null;
  }

  List<T> _decodeList<T>(String key, T Function(Map<String, dynamic>) fromJson, String label) {
    try {
      final jsonString = _prefs?.getString(key);
      if (jsonString == null || jsonString.isEmpty) return <T>[];
      final List decoded = jsonDecode(jsonString) as List;
      return decoded.map((e) => fromJson(e as Map<String, dynamic>)).toList();
    } catch (e) {
      if (kDebugMode) debugPrint('Error loading $label: $e');
      return <T>[];
    }
  }

  // --- CARDS ---
  Future<List<CreditCard>> getCards() async {
    _cardsCache ??= _decodeList<CreditCard>(_kCardsKey, CreditCard.fromJson, 'cards');
    return List<CreditCard>.of(_cardsCache!);
  }

  Future<void> saveCards(List<CreditCard> cards) async {
    _cardsCache = List<CreditCard>.of(cards);
    final encoded = jsonEncode(cards.map((e) => e.toJson()).toList());
    await _prefs?.setString(_kCardsKey, encoded);
  }

  Future<void> saveCard(CreditCard card) async {
    final cards = await getCards();
    final index = cards.indexWhere((c) => c.id == card.id);
    if (index >= 0) {
      cards[index] = card;
    } else {
      cards.add(card);
    }
    await saveCards(cards);
  }

  Future<void> deleteCard(String cardId) async {
    final cards = await getCards();
    cards.removeWhere((c) => c.id == cardId);
    await saveCards(cards);

    // Also remove associated transactions & EMIs
    final txs = await getTransactions();
    final before = txs.length;
    txs.removeWhere((t) => t.cardId == cardId);
    if (txs.length != before) await saveTransactions(txs);

    final emis = await getEmis();
    final emisBefore = emis.length;
    emis.removeWhere((e) => e.cardId == cardId);
    if (emis.length != emisBefore) await saveEmis(emis);
  }

  // --- TRANSACTIONS ---

  static String _dayKey(String cardId, double amount, DateTime date) =>
      '${cardId}_${(amount * 100).round()}_${date.year}_${date.month}_${date.day}';

  /// Legacy tombstone fingerprint (kept for compatibility with stored data).
  static String _legacyFingerprint(String cardId, double amount, DateTime date) =>
      '${cardId}_${amount.toInt()}_${date.year}_${date.month}_${date.day}';

  Future<List<TransactionItem>> getTransactions() async {
    if (_txCache == null) {
      final raw = _decodeList<TransactionItem>(_kTxKey, TransactionItem.fromJson, 'transactions');
      // Only collapse exact id collisions on load; content-based dedup happens at insert time
      // so that legitimately distinct user entries are never silently removed.
      final seen = <String>{};
      _txCache = [for (final tx in raw) if (seen.add(tx.id)) tx];
    }
    return List<TransactionItem>.of(_txCache!);
  }

  Future<void> saveTransactions(List<TransactionItem> transactions) async {
    final seen = <String>{};
    final unique = [for (final tx in transactions) if (seen.add(tx.id)) tx];
    _txCache = unique;
    final encoded = jsonEncode(unique.map((e) => e.toJson()).toList());
    await _prefs?.setString(_kTxKey, encoded);
  }

  Set<String> _deletedSet() => (_prefs?.getStringList(_kDeletedTxKey) ?? const <String>[]).toSet();

  Future<List<String>> getDeletedTransactionIds() async {
    return _prefs?.getStringList(_kDeletedTxKey) ?? [];
  }

  bool _isDeletedIn(
    Set<String> deleted, {
    String? id,
    String? rawSms,
    String? cardId,
    double? amount,
    DateTime? date,
  }) {
    if (id != null && deleted.contains(id)) return true;
    if (rawSms != null && rawSms.isNotEmpty && deleted.contains(rawSms)) return true;
    if (cardId != null && amount != null && date != null) {
      if (deleted.contains(_legacyFingerprint(cardId, amount, date))) return true;
    }
    return false;
  }

  Future<bool> isTransactionDeleted({
    String? id,
    String? rawSms,
    String? cardId,
    double? amount,
    DateTime? date,
  }) async {
    return _isDeletedIn(
      _deletedSet(),
      id: id,
      rawSms: rawSms,
      cardId: cardId,
      amount: amount,
      date: date,
    );
  }

  /// Adds a single transaction. See [addTransactions] for dedup rules.
  Future<bool> addTransaction(TransactionItem transaction) async {
    return (await addTransactions([transaction])) > 0;
  }

  /// Adds many transactions with a single read/write. Returns how many were actually added.
  ///
  /// Dedup rules:
  /// * Any transaction whose id already exists is skipped.
  /// * SMS-sourced transactions (with [TransactionItem.rawSms]) are also skipped when the same
  ///   SMS body is already stored, when the user previously deleted it, or when a transaction
  ///   with the same card, amount and day already exists.
  /// * Manually entered transactions are always added (two identical coffees are allowed).
  Future<int> addTransactions(List<TransactionItem> incoming) async {
    if (incoming.isEmpty) return 0;
    final txs = await getTransactions();
    final deleted = _deletedSet();

    final ids = <String>{for (final t in txs) t.id};
    final smsBodies = <String>{
      for (final t in txs)
        if (t.rawSms != null && t.rawSms!.isNotEmpty) t.rawSms!
    };
    final dayKeys = <String>{for (final t in txs) _dayKey(t.cardId, t.amount, t.date)};

    final added = <TransactionItem>[];
    for (final tx in incoming) {
      if (ids.contains(tx.id)) continue;
      final isSms = tx.rawSms != null && tx.rawSms!.isNotEmpty;
      if (isSms) {
        if (smsBodies.contains(tx.rawSms)) continue;
        if (_isDeletedIn(deleted,
            id: tx.id, rawSms: tx.rawSms, cardId: tx.cardId, amount: tx.amount, date: tx.date)) {
          continue;
        }
        final key = _dayKey(tx.cardId, tx.amount, tx.date);
        if (dayKeys.contains(key)) continue;
        smsBodies.add(tx.rawSms!);
        dayKeys.add(key);
      } else if (deleted.contains(tx.id)) {
        continue;
      }
      ids.add(tx.id);
      added.add(tx);
    }

    if (added.isEmpty) return 0;
    // Latest first
    added.sort((a, b) => b.date.compareTo(a.date));
    await saveTransactions([...added, ...txs]);
    return added.length;
  }

  Future<void> updateTransaction(TransactionItem transaction) async {
    final txs = await getTransactions();
    final index = txs.indexWhere((t) => t.id == transaction.id);
    if (index >= 0) {
      txs[index] = transaction;
      await saveTransactions(txs);
    }
  }

  Future<void> deleteTransaction(String id) async {
    final txs = await getTransactions();
    final itemIndex = txs.indexWhere((t) => t.id == id);
    if (itemIndex < 0) return;

    final tx = txs[itemIndex];
    // Tombstones only matter for SMS-sourced items (so auto-sync doesn't re-import them).
    if (tx.rawSms != null && tx.rawSms!.isNotEmpty) {
      final deletedList = List<String>.from(_prefs?.getStringList(_kDeletedTxKey) ?? const <String>[]);
      final existing = deletedList.toSet();
      for (final entry in [tx.id, tx.rawSms!, _legacyFingerprint(tx.cardId, tx.amount, tx.date)]) {
        if (existing.add(entry)) deletedList.add(entry);
      }
      if (deletedList.length > _kMaxDeletedEntries) {
        deletedList.removeRange(0, deletedList.length - _kMaxDeletedEntries);
      }
      await _prefs?.setStringList(_kDeletedTxKey, deletedList);
    }

    txs.removeAt(itemIndex);
    await saveTransactions(txs);
  }

  // --- EMIS ---
  Future<List<EmiItem>> getEmis() async {
    _emisCache ??= _decodeList<EmiItem>(_kEmisKey, EmiItem.fromJson, 'EMIs');
    return List<EmiItem>.of(_emisCache!);
  }

  Future<void> saveEmis(List<EmiItem> emis) async {
    _emisCache = List<EmiItem>.of(emis);
    final encoded = jsonEncode(emis.map((e) => e.toJson()).toList());
    await _prefs?.setString(_kEmisKey, encoded);
  }

  Future<void> saveEmi(EmiItem emi) async {
    final emis = await getEmis();
    final index = emis.indexWhere((e) => e.id == emi.id);
    if (index >= 0) {
      emis[index] = emi;
    } else {
      emis.add(emi);
    }
    await saveEmis(emis);
  }

  Future<void> deleteEmi(String id) async {
    final emis = await getEmis();
    emis.removeWhere((e) => e.id == id);
    await saveEmis(emis);
  }

  // --- NOTIFICATIONS ---

  /// Synchronous accessor (SharedPreferences keeps values in memory).
  List<String> get dismissedNotificationsSync =>
      _prefs?.getStringList(_kDismissedNotifsKey) ?? const <String>[];

  Future<List<String>> getDismissedNotifications() async => dismissedNotificationsSync;

  Future<void> dismissNotification(String id) async {
    final list = List<String>.from(dismissedNotificationsSync);
    if (!list.contains(id)) {
      list.add(id);
      await _prefs?.setStringList(_kDismissedNotifsKey, list);
    }
  }

  Future<void> clearAllNotifications(List<String> ids) async {
    final list = List<String>.from(dismissedNotificationsSync);
    final existing = list.toSet();
    for (final id in ids) {
      if (existing.add(id)) list.add(id);
    }
    await _prefs?.setStringList(_kDismissedNotifsKey, list);
  }

  Future<void> purgeVault() async {
    _invalidateCaches();
    await _prefs?.clear();
    await _prefs?.reload();
  }

  // --- SETTINGS ---
  bool get autoReadSmsSync => _prefs?.getBool(_kAutoReadSmsKey) ?? true;
  double get alertThresholdSync => _prefs?.getDouble(_kAlertThresholdKey) ?? 80.0;
  bool get cycleResetAlertSync => _prefs?.getBool(_kCycleResetAlertKey) ?? true;

  Future<bool> getAutoReadSms() async => autoReadSmsSync;

  Future<void> setAutoReadSms(bool enabled) async {
    await _prefs?.setBool(_kAutoReadSmsKey, enabled);
  }

  Future<double> getAlertThreshold() async => alertThresholdSync;

  Future<void> setAlertThreshold(double threshold) async {
    await _prefs?.setDouble(_kAlertThresholdKey, threshold);
  }

  Future<bool> getCycleResetAlert() async => cycleResetAlertSync;

  Future<void> setCycleResetAlert(bool enabled) async {
    await _prefs?.setBool(_kCycleResetAlertKey, enabled);
  }

  Future<void> flushCache() async {
    _txCache = null;
    await _prefs?.remove(_kTxKey);
    await _prefs?.remove(_kDeletedTxKey);
  }

  // --- BACKUP ---
  Future<String> exportBackupJson() async {
    final cards = await getCards();
    final txs = await getTransactions();
    final emis = await getEmis();
    final data = {
      'version': '1.4.0',
      'timestamp': DateTime.now().toIso8601String(),
      'cards': cards.map((c) => c.toJson()).toList(),
      'transactions': txs.map((t) => t.toJson()).toList(),
      'emis': emis.map((e) => e.toJson()).toList(),
    };
    return jsonEncode(data);
  }

  /// Restores a backup. The whole payload is parsed and validated before anything is written,
  /// so a malformed backup can never leave the vault half-restored.
  Future<bool> restoreBackupJson(String jsonStr) async {
    try {
      final decoded = jsonDecode(jsonStr);
      if (decoded is! Map<String, dynamic>) return false;

      List<T>? parse<T>(String key, T Function(Map<String, dynamic>) fromJson) {
        final raw = decoded[key];
        if (raw == null) return null;
        return (raw as List).map((e) => fromJson(Map<String, dynamic>.from(e as Map))).toList();
      }

      final cards = parse<CreditCard>('cards', CreditCard.fromJson);
      final txs = parse<TransactionItem>('transactions', TransactionItem.fromJson);
      final emis = parse<EmiItem>('emis', EmiItem.fromJson);
      if (cards == null && txs == null && emis == null) return false;

      if (cards != null) await saveCards(cards);
      if (txs != null) await saveTransactions(txs);
      if (emis != null) await saveEmis(emis);
      return true;
    } catch (e) {
      if (kDebugMode) debugPrint('Restore failed: $e');
      return false;
    }
  }
}
