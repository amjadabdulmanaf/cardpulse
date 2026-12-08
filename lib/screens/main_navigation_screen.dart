import 'dart:async';
import 'package:flutter/material.dart';
import '../models/credit_card.dart';
import '../models/emi.dart';
import '../models/transaction.dart';
import '../services/sms_service.dart';
import '../services/storage_service.dart';
import '../widgets/add_card_dialog.dart';
import '../widgets/add_transaction_dialog.dart';
import '../widgets/fluid_bottom_nav_bar.dart';
import '../widgets/sms_scanner_sheet.dart';
import 'add_emi_screen.dart';
import 'cards_screen.dart';
import 'dashboard_screen.dart';
import 'emi_list_screen.dart';
import 'settings_screen.dart';
import 'transactions_screen.dart';

class MainNavigationScreen extends StatefulWidget {
  final StorageService storageService;

  const MainNavigationScreen({super.key, required this.storageService});

  @override
  State<MainNavigationScreen> createState() => _MainNavigationScreenState();
}

class _MainNavigationScreenState extends State<MainNavigationScreen> with WidgetsBindingObserver {
  /// How often SMS auto-sync runs while the app is in the foreground.
  static const Duration _autoSyncInterval = Duration(seconds: 60);

  int _currentIndex = 2; // Landing page = START in center
  int _dashboardKeyCounter = 0;
  int _cardsKeyCounter = 0;
  int _emisKeyCounter = 0;
  int _spendsKeyCounter = 0;
  int _settingsKeyCounter = 0;
  List<CreditCard> _cards = [];
  List<TransactionItem> _transactions = [];
  List<EmiItem> _emis = [];
  bool _isLoading = true;
  bool _isSyncing = false;
  Timer? _liveAutoSyncTimer;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _loadData(initial: true);
    _startAutoSyncTimer();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _liveAutoSyncTimer?.cancel();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      // New bank SMS most likely arrived while we were in the background.
      _autoScanSms();
      _startAutoSyncTimer();
    } else if (state == AppLifecycleState.paused || state == AppLifecycleState.hidden) {
      // Never poll the inbox in the background: saves battery and CPU.
      _liveAutoSyncTimer?.cancel();
      _liveAutoSyncTimer = null;
    }
  }

  void _startAutoSyncTimer() {
    _liveAutoSyncTimer?.cancel();
    _liveAutoSyncTimer = Timer.periodic(_autoSyncInterval, (_) => _autoScanSms());
  }

  /// Reloads state from storage. Only the very first load shows the full-screen loader;
  /// later reloads update in place so tab state and scroll positions are preserved.
  Future<void> _loadData({bool initial = false}) async {
    final cards = await widget.storageService.getCards();
    final txs = await widget.storageService.getTransactions();
    final emis = await widget.storageService.getEmis();
    if (!mounted) return;

    setState(() {
      _cards = cards;
      _transactions = txs;
      _emis = emis;
      _isLoading = false;
    });

    // The launch-time sync may ask for SMS permission once; periodic syncs never prompt.
    if (initial) _autoScanSms(allowPermissionPrompt: true);
  }

  Future<void> _autoScanSms({bool allowPermissionPrompt = false}) async {
    if (_isSyncing || _cards.isEmpty) return;
    if (!widget.storageService.autoReadSmsSync) return;

    _isSyncing = true;
    try {
      final parsed = await SmsService.fetchAndParseSms(
        _cards,
        requestPermissionIfNeeded: allowPermissionPrompt,
      );
      if (parsed.isEmpty) return;

      final candidates = [
        for (final p in parsed)
          TransactionItem(
            id: 'sms_${p.cardLast4}_${p.date.millisecondsSinceEpoch}_${p.amount.toInt()}_${p.rawBody.hashCode}',
            cardId: p.matchedCardId,
            title: p.merchant,
            amount: p.amount,
            date: p.date,
            category: 'SMS Parsed',
            rawSms: p.rawBody,
          ),
      ];

      final newlyAdded = await widget.storageService.addTransactions(candidates);
      if (newlyAdded > 0 && mounted) {
        final updatedTxs = await widget.storageService.getTransactions();
        if (!mounted) return;
        setState(() => _transactions = updatedTxs);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Auto-synced $newlyAdded new spend${newlyAdded > 1 ? "s" : ""} from SMS!'),
            backgroundColor: const Color(0xFF10B981),
          ),
        );
      }
    } catch (_) {
      // Auto-sync is best effort.
    } finally {
      _isSyncing = false;
    }
  }

  Future<void> _addCard(CreditCard card) async {
    await widget.storageService.saveCard(card);
    await _loadData();
  }

  Future<void> _deleteCard(String cardId) async {
    // Remove from UI synchronously so a dismissed Dismissible never lingers in the tree.
    setState(() {
      _cards = _cards.where((c) => c.id != cardId).toList();
      _transactions = _transactions.where((t) => t.cardId != cardId).toList();
      _emis = _emis.where((e) => e.cardId != cardId).toList();
    });
    await widget.storageService.deleteCard(cardId);
    await _loadData();
  }

  Future<void> _addTransaction(TransactionItem tx) async {
    await widget.storageService.addTransaction(tx);
    await _loadData();
  }

  Future<void> _updateTransaction(TransactionItem tx) async {
    await widget.storageService.updateTransaction(tx);
    await _loadData();
  }

  Future<void> _deleteTransaction(String txId) async {
    setState(() {
      _transactions = _transactions.where((t) => t.id != txId).toList();
    });
    await widget.storageService.deleteTransaction(txId);
    await _loadData();
  }

  Future<void> _addEmi(EmiItem emi) async {
    await widget.storageService.saveEmi(emi);
    await _loadData();
  }

  Future<void> _deleteEmi(String emiId) async {
    setState(() {
      _emis = _emis.where((e) => e.id != emiId).toList();
    });
    await widget.storageService.deleteEmi(emiId);
    await _loadData();
  }

  Future<void> _importSmsTransactions(List<TransactionItem> imported) async {
    final added = await widget.storageService.addTransactions(imported);
    await _loadData();
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Imported $added transaction${added == 1 ? "" : "s"} from SMS!'),
          backgroundColor: const Color(0xFF10B981),
        ),
      );
    }
  }

  void _openAddCardDialog() {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (ctx) => AddCardSheet(
        onSave: _addCard,
      ),
    );
  }

  void _openAddEmiDialog({CreditCard? initialCard}) {
    if (_cards.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Please add a credit card first.')),
      );
      _openAddCardDialog();
      return;
    }
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (ctx) => AddEmiScreen(
          cards: _cards,
          initialCard: initialCard ?? (_cards.isNotEmpty ? _cards.first : null),
          onSave: _addEmi,
        ),
      ),
    );
  }

  void _openAddTransactionDialog({CreditCard? initialCard}) {
    if (_cards.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Please add a credit card first.')),
      );
      _openAddCardDialog();
      return;
    }
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (ctx) => AddTransactionSheet(
        cards: _cards,
        initialCard: initialCard ?? (_cards.isNotEmpty ? _cards.first : null),
        onSave: _addTransaction,
      ),
    );
  }

  void _openSmsScanner() {
    if (_cards.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Add a credit card first to match SMS transactions.')),
      );
      _openAddCardDialog();
      return;
    }
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (ctx) => SmsScannerSheet(
        storageService: widget.storageService,
        cards: _cards,
        existingTransactions: _transactions,
        onImport: _importSmsTransactions,
      ),
    );
  }

  void _incrementKeyCounter(int index) {
    if (index == 0) {
      _cardsKeyCounter++;
      return;
    }
    if (index == 1) {
      _emisKeyCounter++;
      return;
    }
    if (index == 2) {
      _dashboardKeyCounter++;
      return;
    }
    if (index == 3) {
      _spendsKeyCounter++;
      return;
    }
    if (index == 4) {
      _settingsKeyCounter++;
      return;
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_isLoading) {
      return const Scaffold(
        backgroundColor: Color(0xFF0B0F19),
        body: Center(
          child: CircularProgressIndicator(color: Color(0xFF34D399)),
        ),
      );
    }

    // Helper to increment keys and switch tab
    void selectTab(int index) {
      setState(() {
        _incrementKeyCounter(index);
        _currentIndex = index;
      });
    }

    // Screens list for 5 Bottom Nav Tabs
    final screens = [
      // 0. Cards Manager
      CardsScreen(
        key: ValueKey('cards_$_cardsKeyCounter'),
        storageService: widget.storageService,
        cards: _cards,
        transactions: _transactions,
        emis: _emis,
        onAddCard: _addCard,
        onDeleteCard: _deleteCard,
        onAddTransaction: _addTransaction,
        onAddEmi: _addEmi,
        onDeleteTransaction: _deleteTransaction,
        onScanSms: _openSmsScanner,
      ),

      // 1. EMI Management
      EmiListScreen(
        key: ValueKey('emis_$_emisKeyCounter'),
        storageService: widget.storageService,
        cards: _cards,
        transactions: _transactions,
        emis: _emis,
        onAddEmi: _addEmi,
        onDeleteEmi: _deleteEmi,
      ),

      // 2. START / Dashboard (Landing Page)
      DashboardScreen(
        key: ValueKey('dashboard_$_dashboardKeyCounter'),
        storageService: widget.storageService,
        cards: _cards,
        transactions: _transactions,
        emis: _emis,
        onAddCard: _openAddCardDialog,
        onAddEmi: (card) {
          _openAddEmiDialog(initialCard: card);
        },
        onAddSpend: (card) {
          _openAddTransactionDialog(initialCard: card);
        },
        onScanSms: _openSmsScanner,
        onNavigateTab: selectTab,
      ),

      // 3. Spends / Full Transactions
      TransactionsScreen(
        key: ValueKey('spends_$_spendsKeyCounter'),
        storageService: widget.storageService,
        cards: _cards,
        transactions: _transactions,
        emis: _emis,
        onDeleteTransaction: _deleteTransaction,
        onUpdateTransaction: _updateTransaction,
        onUpdateEmi: _addEmi,
        onRefresh: _openSmsScanner,
      ),

      // 4. Settings
      SettingsScreen(
        key: ValueKey('settings_$_settingsKeyCounter'),
        storageService: widget.storageService,
        cards: _cards,
        transactions: _transactions,
        emis: _emis,
        onScanSms: _openSmsScanner,
        onReloadData: () async {
          await _loadData();
          _autoScanSms();
        },
      ),
    ];

    return Scaffold(
      backgroundColor: const Color(0xFF121212),
      body: IndexedStack(
        index: _currentIndex,
        children: screens,
      ),

      // Dynamic Fluid Design Bottom Navigation Bar
      bottomNavigationBar: FluidBottomNavBar(
        selectedIndex: _currentIndex,
        onTabSelected: selectTab,
        items: const [
          FluidNavItem(icon: Icons.credit_card_outlined, label: 'CARDS'),
          FluidNavItem(icon: Icons.calendar_today_outlined, label: 'EMIS'),
          FluidNavItem(icon: Icons.grid_view_rounded, label: 'START', isCenter: true),
          FluidNavItem(icon: Icons.insights_rounded, label: 'SPENDS'),
          FluidNavItem(icon: Icons.settings_outlined, label: 'SETTINGS'),
        ],
      ),
    );
  }
}
