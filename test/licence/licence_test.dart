import 'dart:convert';

import 'package:cryptography/cryptography.dart';
import 'package:duka_pos/src/licence/licence.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/licence_signer.dart';

// Made by the Hub's own Python code (billing.LicenceSigner, test-only key bytes 1..32):
// shop 7, trial, paid_until 2026-12-31, grace_until 2027-01-07, issued 2026-12-17.
const hubPublicKey = 'ebVWLo/mVPlAeLES6KmLp5AfhTrmlb7X4OORC60ElmQ=';
const hubToken =
    'eyJncmFjZV91bnRpbCI6IjIwMjctMDEtMDdUMDA6MDA6MDBaIiwiaXNzdWVkX2F0IjoiMjAyNi0xMi0xN1QwMDowMDowMFoiLCJtYXhfZGV2aWNlcyI6'
    'MywicGFpZF91bnRpbCI6IjIwMjYtMTItMzFUMDA6MDA6MDBaIiwicGxhbiI6bnVsbCwic2hvcCI6Nywic3RhdHVzIjoidHJpYWwiLCJ2IjoxfQ'
    '.lSnC9Cd4zCsxoQpTkY868nqKv0v8YsDJ0EoZg_6JRuftkDUzHKKo21pFX2iWwNmZPDfb-E-3JHPXQYZs63j7Dg';

void main() {
  final verifier = LicenceVerifier(hubPublicKey);

  test('a licence signed by the Hub is accepted and read', () async {
    final l = (await verifier.verify(hubToken))!;
    expect((l.shopId, l.status, l.plan, l.maxDevices, l.onTrial), (7, 'trial', null, 3, true));
    expect(l.paidUntil, DateTime.utc(2026, 12, 31));
    expect(l.graceUntil, DateTime.utc(2027, 1, 7));
  });

  test('state follows the dates on this device', () async {
    final l = (await verifier.verify(hubToken))!;
    expect(l.stateAt(DateTime.utc(2026, 12, 20)), LicenceState.trial);
    expect(l.daysLeftAt(DateTime.utc(2026, 12, 20)), 11);
    expect(l.stateAt(DateTime.utc(2027, 1, 2)), LicenceState.grace);
    expect(l.daysLeftAt(DateTime.utc(2027, 1, 2)), 5);
    expect(l.readOnlyAt(DateTime.utc(2027, 1, 2)), isFalse);
    expect(l.stateAt(DateTime.utc(2027, 1, 7)), LicenceState.expired);
    expect(l.readOnlyAt(DateTime.utc(2027, 1, 8)), isTrue);
    // A clock set back before the Hub signed it counts as the signing time.
    expect(l.daysLeftAt(DateTime.utc(2026, 1, 1)), 14);
  });

  test('changed, foreign or damaged tokens are refused', () async {
    final parts = hubToken.split('.');
    final other = await TestLicenceSigner.sign(paidUntil: DateTime.utc(2030), issuedAt: DateTime.utc(2026));
    expect(await verifier.verify('${other.split('.')[0]}.${parts[1]}'), isNull); // swapped payload
    expect(await verifier.verify(other), isNotNull); // same test key as the Hub fixture
    final stranger = await (await Ed25519().newKeyPair()).extractPublicKey();
    expect(await LicenceVerifier(base64.encode(stranger.bytes)).verify(other), isNull); // another Hub's key
    expect(await verifier.verify('nonsense'), isNull);
    expect(await verifier.verify(''), isNull);
  });

  test('a paid or suspended shop', () async {
    final key = await TestLicenceSigner.publicKeyB64();
    final v = LicenceVerifier(key);
    final now = DateTime.utc(2026, 12, 17);
    final paid = (await v.verify(
      await TestLicenceSigner.sign(status: 'active', plan: 'monthly', paidUntil: DateTime.utc(2027), issuedAt: now),
    ))!;
    expect((paid.onTrial, paid.stateAt(now)), (false, LicenceState.active));
    final suspended = (await v.verify(
      await TestLicenceSigner.sign(status: 'suspended', plan: 'monthly', paidUntil: DateTime.utc(2027), issuedAt: now),
    ))!;
    expect((suspended.stateAt(now), suspended.readOnlyAt(now)), (LicenceState.suspended, true));
  });
}
