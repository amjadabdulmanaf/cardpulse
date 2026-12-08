import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:cardpulse/main.dart';
import 'package:cardpulse/models/credit_card.dart';
import 'package:cardpulse/models/transaction.dart';
import 'package:cardpulse/services/cycle_calculator.dart';
import 'package:cardpulse/services/storage_service.dart';

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  testWidgets('App boots into the splash screen', (WidgetTester tester) async {
    final storage = StorageService();
    await storage.init();

    await tester.pumpWidget(CardPulseApp(storageService: storage));
    // The splash has a repeating progress animation, so pump fixed frames instead of
    // pumpAndSettle (which would never settle).
    await tester.pump(const Duration(milliseconds: 500));

    expect(find.text('CARDPULSE'), findsOneWidget);

    // Unmount so every timer/animation controller is disposed before the test ends.
    await tester.pumpWidget(const SizedBox());
  });

  group('StorageService', () {
    CreditCard card() => CreditCard(
          id: 'c1',
          cardName: 'Test',
          bank: 'HDFC Bank',
          last4: '1234',
          monthlyLimit: 50000,
          billGenerationDay: 15,
        );

    test('manual duplicates are kept, SMS duplicates are skipped', () async {
      final storage = StorageService();
      await storage.init();
      await storage.saveCard(card());
      final day = DateTime(2026, 9, 20);

      await storage.addTransaction(TransactionItem(id: 'm1', cardId: 'c1', title: 'Coffee', amount: 150, date: day));
      await storage.addTransaction(TransactionItem(id: 'm2', cardId: 'c1', title: 'Coffee', amount: 150, date: day));
      expect((await storage.getTransactions()).length, 2);

      final added = await storage.addTransactions([
        TransactionItem(id: 's1', cardId: 'c1', title: 'CAFE', amount: 150, date: day, rawSms: 'Spent Rs 150 card 1234'),
        TransactionItem(id: 's2', cardId: 'c1', title: 'STORE', amount: 999, date: day, rawSms: 'Spent Rs 999 card 1234'),
        TransactionItem(id: 's3', cardId: 'c1', title: 'STORE', amount: 999, date: day, rawSms: 'Spent Rs 999 card 1234'),
      ]);
      expect(added, 1); // s1 matches a manual entry; s3 is the same SMS as s2
      expect((await storage.getTransactions()).length, 3);
    });

    test('deleting an SMS spend prevents re-import but never blocks manual entries', () async {
      final storage = StorageService();
      await storage.init();
      final day = DateTime(2026, 9, 20);
      const sms = 'Spent Rs 500 card 1234';

      await storage.addTransaction(TransactionItem(id: 's1', cardId: 'c1', title: 'X', amount: 500, date: day, rawSms: sms));
      await storage.deleteTransaction('s1');

      expect(await storage.addTransaction(
          TransactionItem(id: 's1b', cardId: 'c1', title: 'X', amount: 500, date: day, rawSms: sms)), isFalse);
      expect(await storage.addTransaction(
          TransactionItem(id: 'm1', cardId: 'c1', title: 'Lunch', amount: 500, date: day)), isTrue);
    });

    test('malformed backup does not partially overwrite data', () async {
      final storage = StorageService();
      await storage.init();
      await storage.saveCard(card());
      final ok = await storage.restoreBackupJson('{"cards": [], "transactions": [{"bad": true}]}');
      expect(ok, isFalse);
      expect((await storage.getCards()).length, 1);
    });
  });

  group('CycleCalculator', () {
    CreditCard cardWithBillDay(int day) => CreditCard(
          id: 'c',
          cardName: 'C',
          bank: 'B',
          last4: '0000',
          monthlyLimit: 1000,
          billGenerationDay: day,
        );

    test('bill day 31 in a 30-day month resets on the 30th', () {
      final cycle = CycleCalculator.getBillingCycle(
        cardWithBillDay(31),
        referenceDate: DateTime(2026, 4, 30),
      );
      expect(cycle.startDate, DateTime(2026, 4, 30));
      expect(cycle.nextResetDate, DateTime(2026, 5, 31));
    });

    test('bill day 31 in February clamps instead of overflowing into March', () {
      expect(CycleCalculator.billDateFor(2026, 2, 31), DateTime(2026, 2, 28));
    });

    test('regular cycle', () {
      final cycle = CycleCalculator.getBillingCycle(
        cardWithBillDay(15),
        referenceDate: DateTime(2026, 8, 20),
      );
      expect(cycle.startDate, DateTime(2026, 8, 15));
      expect(cycle.endDate, DateTime(2026, 9, 14));
    });
  });
}
