import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wristlink_flutter/features/devices/domain/device_directory.dart';
import 'package:wristlink_flutter/features/devices/domain/garmin_device.dart';
import 'package:wristlink_flutter/features/devices/domain/garmin_transport.dart';
import 'package:wristlink_flutter/features/garmin_bridge/garmin_acknowledgement_gateway.dart';
import 'package:wristlink_flutter/features/garmin_bridge/garmin_send_gateway.dart';
import 'package:wristlink_flutter/features/garmin_bridge/garmin_transport_mode_gateway.dart';
import 'package:wristlink_flutter/features/payloads/message_contract.dart';
import 'package:wristlink_flutter/features/send_queue/application/send_queue_delivery_coordinator.dart';
import 'package:wristlink_flutter/features/send_queue/application/send_queue_delivery_service.dart';
import 'package:wristlink_flutter/features/send_queue/background/background_send_scheduler.dart';
import 'package:wristlink_flutter/features/send_queue/data/send_queue_repository.dart';
import 'package:wristlink_flutter/features/send_queue/domain/send_queue_record.dart';
import 'package:wristlink_flutter/features/send_queue/presentation/send_queue_controller.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('SendQueueDeliveryCoordinator', () {
    test(
      'claims a ready target and persists an accepted acknowledgement',
      () async {
        final now = DateTime.utc(2026, 8, 20, 12);
        final repository = _MemoryQueueRepository();
        await repository.enqueue(_pointRecord(_id(1), now));
        final directory = _FakeDeviceDirectory([_readyDevice]);
        final acknowledgements = _FakeAcknowledgementGateway();
        final sendGateway = _FakeSendGateway((deviceId, message) async {
          scheduleMicrotask(() {
            acknowledgements.add(
              _ack(message.id, WatchAcknowledgementStatus.accepted),
            );
          });
          return GarminSendResult(
            status: GarminSendStatus.deliveredToTransport,
            requiresAcknowledgement: true,
          );
        });
        final coordinator = _coordinator(
          repository: repository,
          directory: directory,
          sendGateway: sendGateway,
          acknowledgements: acknowledgements,
          now: () => now,
        );

        await coordinator.start();
        final result = await coordinator.requestDrain(
          QueueDrainTrigger.startup,
        );

        final stored = (await repository.readAll()).single;
        expect(stored.status, SendQueueStatus.sent);
        expect(stored.attemptCount, 1);
        expect(stored.failure, isNull);
        expect(sendGateway.callCount, 1);
        expect(result.hasRetryableWork, isFalse);
        await coordinator.dispose();
        await acknowledgements.close();
      },
    );

    test(
      'keeps offline targets pending and fails missing companions',
      () async {
        final now = DateTime.utc(2026, 8, 20, 12);
        final repository = _MemoryQueueRepository();
        await repository.enqueue(
          _pointRecord(_id(1), now, deviceId: _offlineDevice.id),
        );
        await repository.enqueue(
          _pointRecord(
            _id(2),
            now.add(const Duration(seconds: 1)),
            deviceId: _missingCompanionDevice.id,
          ),
        );
        final coordinator = _coordinator(
          repository: repository,
          directory: _FakeDeviceDirectory([
            _offlineDevice,
            _missingCompanionDevice,
          ]),
          sendGateway: _FakeSendGateway.success(),
          acknowledgements: _FakeAcknowledgementGateway(),
          now: () => now,
        );

        await coordinator.start();
        final result = await coordinator.requestDrain(
          QueueDrainTrigger.startup,
        );
        final records = {
          for (final record in await repository.readAll()) record.id: record,
        };

        expect(records[_id(1)]!.status, SendQueueStatus.pending);
        expect(
          records[_id(1)]!.failure?.code,
          SendQueueFailureCode.targetOffline,
        );
        expect(
          records[_id(1)]!.nextAttemptAt,
          now.add(const Duration(seconds: 15)),
        );
        expect(records[_id(2)]!.status, SendQueueStatus.failed);
        expect(
          records[_id(2)]!.failure?.code,
          SendQueueFailureCode.companionMissing,
        );
        expect(result.hasRetryableWork, isTrue);
        await coordinator.dispose();
      },
    );

    test('classifies transient and terminal transport failures', () async {
      final now = DateTime.utc(2026, 8, 20, 12);
      final repository = _MemoryQueueRepository();
      await repository.enqueue(_pointRecord(_id(1), now));
      await repository.enqueue(
        _pointRecord(_id(2), now.add(const Duration(seconds: 1))),
      );
      final coordinator = _coordinator(
        repository: repository,
        directory: _FakeDeviceDirectory([_readyDevice]),
        sendGateway: _FakeSendGateway((deviceId, message) async {
          if (message.id == _id(1)) {
            throw const GarminSendError(
              GarminSendErrorCode.sdkUnavailable,
              'SDK unavailable.',
            );
          }
          throw const GarminSendError(
            GarminSendErrorCode.appNotInstalled,
            'Companion missing.',
          );
        }),
        acknowledgements: _FakeAcknowledgementGateway(),
        now: () => now,
      );

      await coordinator.start();
      await coordinator.requestDrain(QueueDrainTrigger.foreground);
      final records = {
        for (final record in await repository.readAll()) record.id: record,
      };

      expect(records[_id(1)]!.status, SendQueueStatus.pending);
      expect(
        records[_id(1)]!.failure?.code,
        SendQueueFailureCode.sdkUnavailable,
      );
      expect(
        records[_id(1)]!.nextAttemptAt,
        now.add(const Duration(seconds: 15)),
      );
      expect(records[_id(2)]!.status, SendQueueStatus.failed);
      expect(
        records[_id(2)]!.failure?.code,
        SendQueueFailureCode.companionMissing,
      );
      await coordinator.dispose();
    });

    for (final status in WatchAcknowledgementStatus.values) {
      test(
        'handles ${status.wireName} acknowledgements idempotently',
        () async {
          final now = DateTime.utc(2026, 8, 20, 12);
          final repository = _MemoryQueueRepository();
          await repository.enqueue(_pointRecord(_id(1), now));
          final acknowledgements = _FakeAcknowledgementGateway();
          final coordinator = _coordinator(
            repository: repository,
            directory: _FakeDeviceDirectory([_readyDevice]),
            sendGateway: _FakeSendGateway((deviceId, message) async {
              scheduleMicrotask(
                () => acknowledgements.add(_ack(message.id, status)),
              );
              return GarminSendResult(
                status: GarminSendStatus.deliveredToTransport,
                requiresAcknowledgement: true,
              );
            }),
            acknowledgements: acknowledgements,
            now: () => now,
          );

          await coordinator.start();
          await coordinator.requestDrain(QueueDrainTrigger.submission);
          final stored = (await repository.readAll()).single;
          final expectedStatus = switch (status.outcome) {
            WatchAcknowledgementOutcome.sent => SendQueueStatus.sent,
            WatchAcknowledgementOutcome.failed => SendQueueStatus.failed,
            WatchAcknowledgementOutcome.retryable => SendQueueStatus.pending,
          };
          expect(stored.status, expectedStatus);
          if (status.outcome == WatchAcknowledgementOutcome.retryable) {
            expect(stored.nextAttemptAt, now.add(const Duration(seconds: 15)));
          }

          acknowledgements.add(
            _ack(stored.id, status, acknowledgementId: _id(8)),
          );
          await pumpEventQueue();
          expect((await repository.readAll()).single.status, expectedStatus);
          await coordinator.dispose();
          await acknowledgements.close();
        },
      );
    }

    test('acknowledgement timeout requires explicit retry', () async {
      final now = DateTime.utc(2026, 8, 20, 12);
      final repository = _MemoryQueueRepository();
      await repository.enqueue(_pointRecord(_id(1), now));
      final coordinator = SendQueueDeliveryCoordinator(
        repository: repository,
        deviceDirectory: _FakeDeviceDirectory([_readyDevice]),
        sendGateway: _FakeSendGateway.success(requiresAcknowledgement: true),
        acknowledgementGateway: _FakeAcknowledgementGateway(),
        clock: () => now,
        delay: (_) async {},
      );

      await coordinator.start();
      await coordinator.requestDrain(QueueDrainTrigger.submission);
      final timedOut = (await repository.readAll()).single;
      expect(timedOut.status, SendQueueStatus.failed);
      expect(
        timedOut.failure?.code,
        SendQueueFailureCode.acknowledgementTimeout,
      );

      final retried = await repository.retryFailed(timedOut.id, now);
      expect(retried.id, timedOut.id);
      expect(retried.status, SendQueueStatus.pending);
      await coordinator.dispose();
    });

    test(
      'forwards a malformed event before applying the next valid acknowledgement',
      () async {
        final now = DateTime.utc(2026, 8, 20, 12);
        final repository = _MemoryQueueRepository();
        await repository.enqueue(_pointRecord(_id(1), now));
        final unrelated = _pointRecord(
          _id(2),
          now.add(const Duration(seconds: 1)),
        ).copyWith(status: SendQueueStatus.sent);
        repository.seed(unrelated);
        final acknowledgements = _FakeAcknowledgementGateway();
        const malformed = GarminAcknowledgementDiagnostic(
          code: GarminAcknowledgementDiagnosticCode.invalidContract,
          message: 'Acknowledgement status is malformed.',
          contractErrorCode: ContractErrorCode.malformedPayload,
        );
        final forwarded = Completer<void>();
        final deliveryDiagnostics = <DeliveryDiagnostic>[];
        final sendGateway = _FakeSendGateway((deviceId, message) async {
          acknowledgements.addDiagnostic(malformed);
          await forwarded.future;
          expect(
            (await repository.findById(unrelated.id))!.toJson(),
            unrelated.toJson(),
          );
          acknowledgements.add(
            _ack(message.id, WatchAcknowledgementStatus.accepted),
          );
          return const GarminSendResult(
            status: GarminSendStatus.deliveredToTransport,
            requiresAcknowledgement: true,
          );
        });
        final coordinator = _coordinator(
          repository: repository,
          directory: _FakeDeviceDirectory([_readyDevice]),
          sendGateway: sendGateway,
          acknowledgements: acknowledgements,
          now: () => now,
        );

        final diagnosticSubscription = coordinator.diagnostics.listen((
          diagnostic,
        ) {
          deliveryDiagnostics.add(diagnostic);
          if (!forwarded.isCompleted) forwarded.complete();
        });
        await coordinator.start();
        await coordinator.requestDrain(QueueDrainTrigger.submission);
        await pumpEventQueue();

        expect(deliveryDiagnostics, hasLength(1));
        expect(
          deliveryDiagnostics.single.code,
          DeliveryDiagnosticCode.malformedAcknowledgement,
        );
        expect(deliveryDiagnostics.single.message, malformed.message);
        expect(
          deliveryDiagnostics.single.acknowledgementDiagnosticCode,
          malformed.code,
        );
        expect(
          deliveryDiagnostics.single.contractErrorCode,
          malformed.contractErrorCode,
        );
        expect(
          (await repository.findById(_id(1)))!.status,
          SendQueueStatus.sent,
        );
        expect(
          (await repository.findById(unrelated.id))!.toJson(),
          unrelated.toJson(),
        );

        await diagnosticSubscription.cancel();
        await coordinator.dispose();
        await acknowledgements.close();
      },
    );

    test(
      'overlapping triggers share one drain and one transport attempt',
      () async {
        final now = DateTime.utc(2026, 8, 20, 12);
        final repository = _MemoryQueueRepository();
        await repository.enqueue(_pointRecord(_id(1), now));
        final sendStarted = Completer<void>();
        final finishSend = Completer<GarminSendResult>();
        final acknowledgements = _FakeAcknowledgementGateway();
        final sendGateway = _FakeSendGateway((deviceId, message) {
          sendStarted.complete();
          return finishSend.future;
        });
        final coordinator = _coordinator(
          repository: repository,
          directory: _FakeDeviceDirectory([_readyDevice]),
          sendGateway: sendGateway,
          acknowledgements: acknowledgements,
          now: () => now,
        );

        await coordinator.start();
        final first = coordinator.requestDrain(QueueDrainTrigger.startup);
        await sendStarted.future;
        final second = coordinator.requestDrain(QueueDrainTrigger.foreground);
        expect(identical(first, second), isTrue);
        finishSend.complete(
          const GarminSendResult(
            status: GarminSendStatus.deliveredToTransport,
            requiresAcknowledgement: true,
          ),
        );
        acknowledgements.add(_ack(_id(1), WatchAcknowledgementStatus.accepted));
        await Future.wait([first, second]);

        expect(sendGateway.callCount, 1);
        expect(
          (await repository.readAll()).single.status,
          SendQueueStatus.sent,
        );
        await coordinator.dispose();
        await acknowledgements.close();
      },
    );

    test('recovers expired interrupted sends as unknown delivery', () async {
      final now = DateTime.utc(2026, 8, 20, 12);
      final repository = _MemoryQueueRepository();
      final sending =
          _pointRecord(
            _id(1),
            now.subtract(const Duration(minutes: 2)),
          ).copyWith(
            status: SendQueueStatus.sending,
            attemptCount: 1,
            acknowledgementDeadline: now.subtract(const Duration(minutes: 1)),
          );
      repository.seed(sending);
      final acknowledgements = _FakeAcknowledgementGateway();
      final coordinator = _coordinator(
        repository: repository,
        directory: _FakeDeviceDirectory([_readyDevice]),
        sendGateway: _FakeSendGateway.success(),
        acknowledgements: acknowledgements,
        now: () => now,
      );

      await coordinator.start();
      final recovered = (await repository.readAll()).single;
      expect(recovered.status, SendQueueStatus.failed);
      expect(
        recovered.failure?.code,
        SendQueueFailureCode.deliveryOutcomeUnknown,
      );

      final diagnostics = <DeliveryDiagnostic>[];
      final subscription = coordinator.diagnostics.listen(diagnostics.add);
      acknowledgements.add(_ack(_id(9), WatchAcknowledgementStatus.accepted));
      await pumpEventQueue();
      expect(
        diagnostics.single.code,
        DeliveryDiagnosticCode.unknownAcknowledgement,
      );
      await subscription.cancel();
      await coordinator.dispose();
      await acknowledgements.close();
    });

    test(
      'leaves an acknowledged send recoverable at a platform deadline',
      () async {
        var now = DateTime.utc(2026, 8, 20, 12);
        final executionDeadline = now.add(const Duration(seconds: 5));
        final repository = _MemoryQueueRepository();
        await repository.enqueue(_pointRecord(_id(1), now));
        final coordinator = SendQueueDeliveryCoordinator(
          repository: repository,
          deviceDirectory: _FakeDeviceDirectory([_readyDevice]),
          sendGateway: _FakeSendGateway.success(requiresAcknowledgement: true),
          acknowledgementGateway: _FakeAcknowledgementGateway(),
          clock: () => now,
          delay: (_) async {
            now = executionDeadline;
          },
        );

        await coordinator.start();
        final result = await coordinator.requestDrain(
          QueueDrainTrigger.background,
          deadline: executionDeadline,
        );

        expect(
          (await repository.readAll()).single.status,
          SendQueueStatus.sending,
        );
        expect(result.hasRetryableWork, isTrue);
        await coordinator.dispose();
      },
    );
  });

  group('DEV transport admission', () {
    for (final acknowledged in [true, false]) {
      test(
        'uncertain tethered write ${acknowledged ? 'can be acknowledged' : 'requires explicit retry at expiry'}',
        () async {
          var now = DateTime.utc(2026, 8, 20, 12);
          final deadline = now.add(const Duration(seconds: 30));
          final target = _sessionDevice(GarminConnectionMode.tethered, 1);
          final repository = _MemoryQueueRepository();
          final record = _pointRecord(_id(1), now, deviceId: target.id);
          await repository.enqueue(record);
          final mode = _LeaseModeGateway(target.transportSession!, () => now);
          final acknowledgements = _FakeAcknowledgementGateway();
          final waiting = Completer<void>();
          final timeElapsed = Completer<void>();
          final send = _FakeSendGateway((_, _) async {
            throw const GarminSendError(
              GarminSendErrorCode.transportOutcomeUnknown,
              'The Garmin simulator write may have reached the watch.',
            );
          });
          final coordinator = SendQueueDeliveryCoordinator(
            repository: repository,
            deviceDirectory: _FakeDeviceDirectory([target]),
            sendGateway: send,
            acknowledgementGateway: acknowledgements,
            transportModeGateway: mode,
            clock: () => now,
            delay: (duration) {
              expect(now.add(duration), deadline);
              waiting.complete();
              return timeElapsed.future;
            },
          );
          await coordinator.start();
          final drain = coordinator.requestDrain(QueueDrainTrigger.submission);
          await waiting.future;
          final sending = (await repository.findById(record.id))!;
          expect(sending.status, SendQueueStatus.sending);
          expect(sending.acknowledgementDeadline, deadline);
          expect(mode.active.values, [deadline]);

          if (acknowledged) {
            acknowledgements.add(
              _ack(record.id, WatchAcknowledgementStatus.accepted),
            );
          } else {
            now = deadline;
            timeElapsed.complete();
          }
          await drain;
          final settled = (await repository.findById(record.id))!;
          expect(
            settled.status,
            acknowledged ? SendQueueStatus.sent : SendQueueStatus.failed,
          );
          expect(
            settled.failure?.code,
            acknowledged ? null : SendQueueFailureCode.deliveryOutcomeUnknown,
          );
          expect(settled.id, record.id);
          expect(settled.deviceId, record.deviceId);
          expect(mode.active, isEmpty);
          await coordinator.requestDrain(QueueDrainTrigger.deviceReadiness);
          expect(send.callCount, 1);
          if (!timeElapsed.isCompleted) timeElapsed.complete();
          await coordinator.dispose();
          await acknowledgements.close();
        },
      );
    }

    for (final startingMode in GarminConnectionMode.values) {
      test(
        'switches from ${startingMode.name} after durable acknowledgement',
        () async {
          final now = DateTime.utc(2026, 8, 20, 12);
          final nextMode = startingMode == GarminConnectionMode.wireless
              ? GarminConnectionMode.tethered
              : GarminConnectionMode.wireless;
          final source = _sessionDevice(startingMode, 10);
          final destination = _sessionDevice(nextMode, 11);
          final repository = _MemoryQueueRepository();
          final mode = _LeaseModeGateway(source.transportSession!, () => now);
          final directory = _FakeDeviceDirectory([source]);
          final staleDirectory = _FakeDeviceDirectory([source]);
          final acknowledgements = _FakeAcknowledgementGateway();
          final workerAcknowledgements = _FakeAcknowledgementGateway();
          final sendStarted = Completer<void>();
          final foregroundSend = _FakeSendGateway((deviceId, message) async {
            expect(deviceId, source.id);
            expect(mode.active, hasLength(1));
            expect(
              (await repository.findById(message.id))!.status,
              SendQueueStatus.sending,
            );
            sendStarted.complete();
            return const GarminSendResult(
              status: GarminSendStatus.deliveredToTransport,
              requiresAcknowledgement: true,
            );
          });
          mode.onRelease = (admission) async {
            if (admission.deviceId == source.id) {
              expect(
                (await repository.findById(_id(1)))!.status,
                SendQueueStatus.sent,
              );
            }
          };
          final workerSend = _FakeSendGateway((deviceId, message) async {
            expect(deviceId, destination.id);
            workerAcknowledgements.add(
              _ack(message.id, WatchAcknowledgementStatus.accepted),
            );
            return const GarminSendResult(
              status: GarminSendStatus.deliveredToTransport,
              requiresAcknowledgement: true,
            );
          });
          await repository.enqueue(
            _pointRecord(_id(1), now, deviceId: source.id),
          );
          final inactive = _pointRecord(
            _id(2),
            now.add(const Duration(seconds: 1)),
            deviceId: destination.id,
          );
          await repository.enqueue(inactive);
          final foreground = _coordinator(
            repository: repository,
            directory: directory,
            sendGateway: foregroundSend,
            acknowledgements: acknowledgements,
            modeGateway: mode,
            now: () => now,
          );
          final worker = _coordinator(
            repository: repository,
            directory: staleDirectory,
            sendGateway: workerSend,
            acknowledgements: workerAcknowledgements,
            modeGateway: mode,
            now: () => now,
          );
          await foreground.start();
          await worker.start();
          final firstDrain = foreground.requestDrain(
            QueueDrainTrigger.submission,
          );
          await sendStarted.future;
          await pumpEventQueue();
          final admission = foregroundSend.admissions.single!;
          expect(admission.session, source.transportSession);
          expect(mode.active[admission], now.add(const Duration(seconds: 30)));
          final switching = mode.setMode(nextMode);
          expect(mode.state.isTransitioning, isTrue);
          final laterSource = _pointRecord(_id(3), now, deviceId: source.id);
          await repository.enqueue(laterSource);
          await worker.requestDrain(QueueDrainTrigger.background);
          expect(workerSend.callCount, 0);
          expect((await repository.findById(laterSource.id))!.attemptCount, 0);
          expect(
            (await repository.findById(inactive.id))!.status,
            SendQueueStatus.pending,
          );
          expect(mode.state.isTransitioning, isTrue);

          acknowledgements.add(
            _ack(_id(1), WatchAcknowledgementStatus.accepted),
          );
          await firstDrain;
          await switching;
          expect(mode.state.session, destination.transportSession);
          staleDirectory.replaceDevices([destination]);
          await worker.requestDrain(QueueDrainTrigger.deviceReadiness);
          final stored = (await repository.findById(inactive.id))!;
          expect(stored.id, inactive.id);
          expect(stored.deviceId, inactive.deviceId);
          expect(stored.message.toJson(), inactive.message.toJson());
          expect(stored.status, SendQueueStatus.sent);
          expect(
            (await repository.findById(laterSource.id))!.status,
            SendQueueStatus.pending,
          );
          expect(
            workerSend.admissions.single!.session,
            destination.transportSession,
          );
          expect(mode.active, isEmpty);
          expect(foregroundSend.callCount, 1);
          await foreground.dispose();
          await worker.dispose();
          await acknowledgements.close();
          await workerAcknowledgements.close();
        },
      );
    }

    test(
      'concurrent foreground and worker claims release only the losing token',
      () async {
        final now = DateTime.utc(2026, 8, 20, 12);
        final source = _sessionDevice(GarminConnectionMode.wireless, 1);
        final repository = _MemoryQueueRepository();
        await repository.enqueue(
          _pointRecord(_id(1), now, deviceId: source.id),
        );
        final mode = _LeaseModeGateway(source.transportSession!, () => now);
        final bothAdmitted = Completer<void>();
        mode.onAcquire = () async {
          if (mode.active.length == 2) bothAdmitted.complete();
          await bothAdmitted.future;
        };
        final acknowledgement = _FakeAcknowledgementGateway();
        final sendStarted = Completer<void>();
        final send = _FakeSendGateway((deviceId, message) async {
          sendStarted.complete();
          return const GarminSendResult(
            status: GarminSendStatus.deliveredToTransport,
            requiresAcknowledgement: true,
          );
        });
        final first = _coordinator(
          repository: repository,
          directory: _FakeDeviceDirectory([source]),
          sendGateway: send,
          acknowledgements: acknowledgement,
          modeGateway: mode,
          now: () => now,
        );
        final second = _coordinator(
          repository: repository,
          directory: _FakeDeviceDirectory([source]),
          sendGateway: send,
          acknowledgements: acknowledgement,
          modeGateway: mode,
          now: () => now,
        );
        await first.start();
        await second.start();
        final drains = [
          first.requestDrain(QueueDrainTrigger.foreground),
          second.requestDrain(QueueDrainTrigger.background),
        ];
        await sendStarted.future;
        await pumpEventQueue();
        expect(send.callCount, 1);
        expect(mode.released, hasLength(1));
        expect(mode.active.keys.single, send.admissions.single);
        expect(await mode.releaseAdmission(mode.released.single), isFalse);
        expect(mode.active, hasLength(1));
        acknowledgement.add(_ack(_id(1), WatchAcknowledgementStatus.accepted));
        await Future.wait(drains);
        expect(mode.active, isEmpty);
        expect(mode.released, hasLength(2));
        expect((await repository.findById(_id(1)))!.attemptCount, 1);
        expect(
          (await repository.findById(_id(1)))!.status,
          SendQueueStatus.sent,
        );
        await first.dispose();
        await second.dispose();
        await acknowledgement.close();
      },
    );

    test(
      'a failed claim releases admission without invoking transport',
      () async {
        final now = DateTime.utc(2026, 8, 20, 12);
        final source = _sessionDevice(GarminConnectionMode.wireless, 1);
        final repository = _MemoryQueueRepository();
        await repository.enqueue(
          _pointRecord(_id(1), now, deviceId: source.id),
        );
        final mode = _LeaseModeGateway(source.transportSession!, () => now);
        repository.claimFailure = const QueueStorageException(
          QueueStorageErrorCode.unavailable,
          'Claim failed.',
        );
        repository.onClaim = () => expect(mode.active, hasLength(1));
        final send = _FakeSendGateway.success();
        final acknowledgement = _FakeAcknowledgementGateway();
        final coordinator = _coordinator(
          repository: repository,
          directory: _FakeDeviceDirectory([source]),
          sendGateway: send,
          acknowledgements: acknowledgement,
          modeGateway: mode,
          now: () => now,
        );
        await coordinator.start();
        await expectLater(
          coordinator.requestDrain(QueueDrainTrigger.startup),
          throwsA(isA<QueueStorageException>()),
        );
        expect(send.callCount, 0);
        expect(mode.released, hasLength(1));
        expect(mode.active, isEmpty);
        expect(
          (await repository.findById(_id(1)))!.status,
          SendQueueStatus.pending,
        );
        await coordinator.dispose();
        await acknowledgement.close();
      },
    );

    for (final storageFailure in [false, true]) {
      test(
        'retains the recovery lease after ${storageFailure ? 'outcome storage failure' : 'worker budget expiry'}',
        () async {
          var now = DateTime.utc(2026, 8, 20, 12);
          final source = _sessionDevice(GarminConnectionMode.tethered, 1);
          final destination = _sessionDevice(GarminConnectionMode.wireless, 2);
          final repository = _MemoryQueueRepository();
          await repository.enqueue(
            _pointRecord(_id(1), now, deviceId: source.id),
          );
          final mode = _LeaseModeGateway(source.transportSession!, () => now);
          final send = _FakeSendGateway.success(requiresAcknowledgement: true);
          final acknowledgements = _FakeAcknowledgementGateway();
          final workerDeadline = now.add(const Duration(seconds: 5));
          if (storageFailure) {
            repository.transitionFailure = const QueueStorageException(
              QueueStorageErrorCode.unavailable,
              'Outcome failed to persist.',
            );
          }
          final worker = SendQueueDeliveryCoordinator(
            repository: repository,
            deviceDirectory: _FakeDeviceDirectory([source]),
            sendGateway: send,
            acknowledgementGateway: acknowledgements,
            transportModeGateway: mode,
            clock: () => now,
            delay: (_) async {
              now = workerDeadline;
            },
          );
          await worker.start();
          final drain = worker.requestDrain(
            QueueDrainTrigger.background,
            deadline: workerDeadline,
          );
          if (storageFailure) {
            await expectLater(drain, throwsA(isA<QueueStorageException>()));
          } else {
            await drain;
          }
          await worker.dispose();
          await acknowledgements.close();
          expect(send.callCount, 1);
          expect(mode.released, isEmpty);
          final abandoned = (await repository.findById(_id(1)))!;
          final token = send.admissions.single!;
          expect(abandoned.status, SendQueueStatus.sending);
          expect(abandoned.acknowledgementDeadline, mode.active[token]);
          final switching = mode.setMode(GarminConnectionMode.wireless);
          expect(mode.state.isTransitioning, isTrue);
          now = abandoned.acknowledgementDeadline!;
          mode.expire();
          await switching;
          repository.transitionFailure = null;

          final next = _pointRecord(_id(2), now, deviceId: destination.id);
          await repository.enqueue(next);
          final nextAcknowledgements = _FakeAcknowledgementGateway();
          final newSend = _FakeSendGateway((deviceId, message) async {
            expect(deviceId, destination.id);
            expect(
              (await repository.findById(abandoned.id))!.failure?.code,
              SendQueueFailureCode.deliveryOutcomeUnknown,
            );
            expect(await mode.releaseAdmission(token), isFalse);
            expect(mode.active, hasLength(1));
            nextAcknowledgements.add(
              _ack(abandoned.id, WatchAcknowledgementStatus.accepted),
            );
            nextAcknowledgements.add(
              _ack(message.id, WatchAcknowledgementStatus.accepted),
            );
            return const GarminSendResult(
              status: GarminSendStatus.deliveredToTransport,
              requiresAcknowledgement: true,
            );
          });
          final foreground = _coordinator(
            repository: repository,
            directory: _FakeDeviceDirectory([destination]),
            sendGateway: newSend,
            acknowledgements: nextAcknowledgements,
            modeGateway: mode,
            now: () => now,
          );
          final diagnostics = <DeliveryDiagnostic>[];
          final subscription = foreground.diagnostics.listen(diagnostics.add);
          await foreground.start();
          await foreground.requestDrain(QueueDrainTrigger.deviceReadiness);
          await pumpEventQueue();
          expect(
            (await repository.findById(abandoned.id))!.status,
            SendQueueStatus.failed,
          );
          expect((await repository.findById(abandoned.id))!.attemptCount, 1);
          expect(
            (await repository.findById(next.id))!.status,
            SendQueueStatus.sent,
          );
          expect(
            diagnostics.any(
              (item) =>
                  item.code == DeliveryDiagnosticCode.lateAcknowledgement &&
                  item.messageId == abandoned.id,
            ),
            isTrue,
          );
          expect(mode.active, isEmpty);
          await subscription.cancel();
          await foreground.dispose();
          await nextAcknowledgements.close();
        },
      );
    }

    test(
      'acknowledgement timeout persists failure before releasing admission',
      () async {
        var now = DateTime.utc(2026, 8, 20, 12);
        final source = _sessionDevice(GarminConnectionMode.tethered, 1);
        final repository = _MemoryQueueRepository();
        await repository.enqueue(
          _pointRecord(_id(1), now, deviceId: source.id),
        );
        final mode = _LeaseModeGateway(source.transportSession!, () => now);
        final send = _FakeSendGateway.success(requiresAcknowledgement: true);
        final acks = _FakeAcknowledgementGateway();
        mode.onRelease = (_) async {
          expect(
            (await repository.findById(_id(1)))!.failure?.code,
            SendQueueFailureCode.acknowledgementTimeout,
          );
        };
        final coordinator = SendQueueDeliveryCoordinator(
          repository: repository,
          deviceDirectory: _FakeDeviceDirectory([source]),
          sendGateway: send,
          acknowledgementGateway: acks,
          transportModeGateway: mode,
          clock: () => now,
          delay: (duration) async {
            now = now.add(duration);
          },
        );
        await coordinator.start();
        await coordinator.requestDrain(QueueDrainTrigger.startup);
        expect(
          (await repository.findById(_id(1)))!.status,
          SendQueueStatus.failed,
        );
        expect(mode.active, isEmpty);
        expect(send.callCount, 1);
        await coordinator.dispose();
        await acks.close();
      },
    );

    test(
      'transport failure releases only after persisting its outcome',
      () async {
        final now = DateTime.utc(2026, 8, 20, 12);
        final source = _sessionDevice(GarminConnectionMode.wireless, 1);
        final repository = _MemoryQueueRepository();
        await repository.enqueue(
          _pointRecord(_id(1), now, deviceId: source.id),
        );
        final mode = _LeaseModeGateway(source.transportSession!, () => now);
        final send = _FakeSendGateway(
          (_, _) async => throw const GarminSendError(
            GarminSendErrorCode.deviceUnavailable,
            'Disconnected.',
          ),
        );
        mode.onRelease = (_) async {
          final row = (await repository.findById(_id(1)))!;
          expect(row.status, SendQueueStatus.pending);
          expect(row.failure?.code, SendQueueFailureCode.deviceDisconnected);
        };
        final acks = _FakeAcknowledgementGateway();
        final coordinator = _coordinator(
          repository: repository,
          directory: _FakeDeviceDirectory([source]),
          sendGateway: send,
          acknowledgements: acks,
          modeGateway: mode,
          now: () => now,
        );
        await coordinator.start();
        await coordinator.requestDrain(QueueDrainTrigger.startup);
        expect(send.callCount, 1);
        expect(mode.released, hasLength(1));
        expect(mode.active, isEmpty);
        await coordinator.dispose();
        await acks.close();
      },
    );

    test(
      'successful transport extends its lease and durable acknowledgement deadline together',
      () async {
        var now = DateTime.utc(2026, 8, 20, 12);
        final originalDeadline = now.add(const Duration(seconds: 30));
        final source = _sessionDevice(GarminConnectionMode.tethered, 5);
        final repository = _MemoryQueueRepository();
        await repository.enqueue(
          _pointRecord(_id(1), now, deviceId: source.id),
        );
        final mode = _LeaseModeGateway(source.transportSession!, () => now);
        final acks = _FakeAcknowledgementGateway();
        final sendStarted = Completer<void>();
        final send = _FakeSendGateway((_, message) async {
          expect(mode.active.values.single, originalDeadline);
          expect(
            (await repository.findById(message.id))!.acknowledgementDeadline,
            originalDeadline,
          );
          now = now.add(const Duration(seconds: 10));
          sendStarted.complete();
          return const GarminSendResult(
            status: GarminSendStatus.deliveredToTransport,
            requiresAcknowledgement: true,
          );
        });
        final coordinator = _coordinator(
          repository: repository,
          directory: _FakeDeviceDirectory([source]),
          sendGateway: send,
          acknowledgements: acks,
          modeGateway: mode,
          now: () => now,
        );
        await coordinator.start();
        final drain = coordinator.requestDrain(QueueDrainTrigger.startup);
        await sendStarted.future;
        await pumpEventQueue();
        final expected = originalDeadline.add(const Duration(seconds: 10));
        expect(mode.active.values.single, expected);
        expect(
          (await repository.findById(_id(1)))!.acknowledgementDeadline,
          expected,
        );
        acks.add(_ack(_id(1), WatchAcknowledgementStatus.accepted));
        await drain;
        expect(
          (await repository.findById(_id(1)))!.status,
          SendQueueStatus.sent,
        );
        expect(mode.active, isEmpty);
        await coordinator.dispose();
        await acks.close();
      },
    );

    test('stale admission denial leaves the original target pending', () async {
      final now = DateTime.utc(2026, 8, 20, 12);
      final source = _sessionDevice(GarminConnectionMode.wireless, 1);
      final replacement = _sessionDevice(GarminConnectionMode.tethered, 2);
      final repository = _MemoryQueueRepository();
      final record = _pointRecord(_id(1), now, deviceId: source.id);
      await repository.enqueue(record);
      final mode = _LeaseModeGateway(replacement.transportSession!, () => now);
      final send = _FakeSendGateway.success();
      final acks = _FakeAcknowledgementGateway();
      final coordinator = _coordinator(
        repository: repository,
        directory: _FakeDeviceDirectory([source]),
        sendGateway: send,
        acknowledgements: acks,
        modeGateway: mode,
        now: () => now,
      );
      await coordinator.start();
      await coordinator.requestDrain(QueueDrainTrigger.foreground);
      final stored = (await repository.findById(record.id))!;
      expect(stored.status, SendQueueStatus.pending);
      expect(stored.deviceId, record.deviceId);
      expect(stored.attemptCount, 0);
      expect(send.callCount, 0);
      await coordinator.dispose();
      await acks.close();
    });
  });

  group('SendQueueDeliveryService', () {
    test(
      'startup drain does not block initialization and disposal awaits it',
      () async {
        final now = DateTime.utc(2026, 8, 20, 12);
        final repository = _MemoryQueueRepository();
        await repository.enqueue(_pointRecord(_id(1), now));
        final directory = _FakeDeviceDirectory([_readyDevice]);
        final acknowledgements = _FakeAcknowledgementGateway();
        final sendStarted = Completer<void>();
        final finishSend = Completer<GarminSendResult>();
        final service = SendQueueDeliveryService(
          repository: repository,
          controller: SendQueueController(repository),
          coordinator: _coordinator(
            repository: repository,
            directory: directory,
            sendGateway: _FakeSendGateway((deviceId, message) async {
              sendStarted.complete();
              final result = await finishSend.future;
              scheduleMicrotask(() {
                acknowledgements.add(
                  _ack(message.id, WatchAcknowledgementStatus.accepted),
                );
              });
              return result;
            }),
            acknowledgements: acknowledgements,
            now: () => now,
          ),
          deviceDirectory: directory,
          backgroundScheduler: _FakeBackgroundScheduler(),
          clock: () => now,
        );

        final initialization = service.initialize();
        await sendStarted.future;
        var initializationCompleted = false;
        unawaited(
          initialization.whenComplete(() {
            initializationCompleted = true;
          }),
        );
        await pumpEventQueue();

        expect(initializationCompleted, isTrue);
        expect(
          (await repository.readAll()).single.status,
          SendQueueStatus.sending,
        );

        final disposal = service.disposeService();
        var disposalCompleted = false;
        unawaited(
          disposal.whenComplete(() {
            disposalCompleted = true;
          }),
        );
        await pumpEventQueue();
        expect(disposalCompleted, isFalse);

        finishSend.complete(
          const GarminSendResult(
            status: GarminSendStatus.deliveredToTransport,
            requiresAcknowledgement: true,
          ),
        );
        await disposal;

        expect(
          (await repository.readAll()).single.status,
          SendQueueStatus.sent,
        );
        expect(repository.closeCount, 1);
        await acknowledgements.close();
      },
    );

    test(
      'submission returns pending while overlapping delivery updates controller',
      () async {
        final now = DateTime.utc(2026, 8, 20, 12);
        final repository = _MemoryQueueRepository();
        final controller = SendQueueController(repository);
        final directory = _FakeDeviceDirectory([_readyDevice]);
        final acknowledgements = _FakeAcknowledgementGateway();
        final sendStarted = Completer<void>();
        final sendGateway = _FakeSendGateway((deviceId, message) async {
          sendStarted.complete();
          return const GarminSendResult(
            status: GarminSendStatus.deliveredToTransport,
            requiresAcknowledgement: true,
          );
        });
        final service = SendQueueDeliveryService(
          repository: repository,
          controller: controller,
          coordinator: _coordinator(
            repository: repository,
            directory: directory,
            sendGateway: sendGateway,
            acknowledgements: acknowledgements,
            now: () => now,
          ),
          deviceDirectory: directory,
          backgroundScheduler: _FakeBackgroundScheduler(),
          clock: () => now,
        );

        await service.initialize();
        final submitted = await service.submit(_pointRecord(_id(1), now));

        expect(submitted.status, SendQueueStatus.pending);
        await sendStarted.future;
        await pumpEventQueue(times: 10);
        expect(controller.records.single.status, SendQueueStatus.sending);

        final overlapping = service.trigger(QueueDrainTrigger.deviceReadiness);
        acknowledgements.add(_ack(_id(1), WatchAcknowledgementStatus.accepted));
        await overlapping;
        await pumpEventQueue(times: 10);

        expect(sendGateway.callCount, 1);
        expect(controller.records.single.status, SendQueueStatus.sent);
        await service.disposeService();
        await acknowledgements.close();
      },
    );

    test('reports errors from asynchronous startup delivery', () async {
      final now = DateTime.utc(2026, 8, 20, 12);
      final repository = _MemoryQueueRepository();
      final directory = _FakeDeviceDirectory([_readyDevice]);
      final acknowledgements = _FakeAcknowledgementGateway();
      final error = StateError('Scheduling failed.');
      final reported = Completer<FlutterErrorDetails>();
      final previousErrorHandler = FlutterError.onError;
      FlutterError.onError = (details) {
        if (!reported.isCompleted) reported.complete(details);
      };
      addTearDown(() {
        FlutterError.onError = previousErrorHandler;
      });
      final service = SendQueueDeliveryService(
        repository: repository,
        controller: SendQueueController(repository),
        coordinator: _coordinator(
          repository: repository,
          directory: directory,
          sendGateway: _FakeSendGateway.success(),
          acknowledgements: acknowledgements,
          now: () => now,
        ),
        deviceDirectory: directory,
        backgroundScheduler: _FakeBackgroundScheduler(reconcileError: error),
        clock: () => now,
      );

      await service.initialize();
      final details = await reported.future;

      expect(details.exception, same(error));
      expect(
        details.context.toString(),
        contains('asynchronous startup queue drain'),
      );
      await service.disposeService();
      await acknowledgements.close();
    });

    test(
      'foreground hydration recovers failed startup before draining',
      () async {
        final now = DateTime.utc(2026, 8, 20, 12);
        final repository = _MemoryQueueRepository();
        await repository.enqueue(_pointRecord(_id(1), now));
        final directory = _FakeDeviceDirectory(
          [_unknownDevice],
          hydrationResults: [
            const DeviceRefreshFailure(
              GarminDiscoveryError(
                GarminDiscoveryErrorCode.sdkUnavailable,
                'SDK unavailable during startup.',
              ),
            ),
            const DeviceRefreshSuccess([_readyDevice]),
          ],
        );
        expect(await directory.hydrateTransport(), isA<DeviceRefreshFailure>());
        final acknowledgements = _FakeAcknowledgementGateway();
        final sendGateway = _FakeSendGateway((deviceId, message) async {
          scheduleMicrotask(() {
            acknowledgements.add(
              _ack(message.id, WatchAcknowledgementStatus.accepted),
            );
          });
          return const GarminSendResult(
            status: GarminSendStatus.deliveredToTransport,
            requiresAcknowledgement: true,
          );
        });
        final service = SendQueueDeliveryService(
          repository: repository,
          controller: SendQueueController(repository),
          coordinator: _coordinator(
            repository: repository,
            directory: directory,
            sendGateway: sendGateway,
            acknowledgements: acknowledgements,
            now: () => now,
          ),
          deviceDirectory: directory,
          backgroundScheduler: _FakeBackgroundScheduler(),
          clock: () => now,
        );

        await service.initialize();
        expect(sendGateway.callCount, 0);
        expect(
          (await repository.readAll()).single.status,
          SendQueueStatus.pending,
        );

        await Future.wait([
          service.trigger(QueueDrainTrigger.foreground),
          service.trigger(QueueDrainTrigger.foreground),
        ]);

        expect(directory.hydrationCallCount, 2);
        expect(sendGateway.callCount, 1);
        expect(
          (await repository.readAll()).single.status,
          SendQueueStatus.sent,
        );
        await service.disposeService();
        await acknowledgements.close();
      },
    );

    test(
      'readiness changes bypass backoff through the shared drain path',
      () async {
        final now = DateTime.utc(2026, 8, 20, 12);
        final repository = _MemoryQueueRepository();
        await repository.enqueue(_pointRecord(_id(1), now));
        final directory = _FakeDeviceDirectory([_offlineDevice]);
        final acknowledgements = _FakeAcknowledgementGateway();
        final coordinator = _coordinator(
          repository: repository,
          directory: directory,
          sendGateway: _FakeSendGateway((deviceId, message) async {
            scheduleMicrotask(() {
              acknowledgements.add(
                _ack(message.id, WatchAcknowledgementStatus.accepted),
              );
            });
            return const GarminSendResult(
              status: GarminSendStatus.deliveredToTransport,
              requiresAcknowledgement: true,
            );
          }),
          acknowledgements: acknowledgements,
          now: () => now,
        );
        final scheduler = _FakeBackgroundScheduler();
        final service = SendQueueDeliveryService(
          repository: repository,
          controller: SendQueueController(repository),
          coordinator: coordinator,
          deviceDirectory: directory,
          backgroundScheduler: scheduler,
          clock: () => now,
        );

        await service.initialize();
        await pumpEventQueue(times: 10);
        expect(
          (await repository.readAll()).single.status,
          SendQueueStatus.pending,
        );
        expect((await repository.readAll()).single.nextAttemptAt, isNotNull);

        directory.replaceDevices([_readyDevice]);
        await pumpEventQueue(times: 20);

        expect(
          (await repository.readAll()).single.status,
          SendQueueStatus.sent,
        );
        expect(scheduler.reconcileCount, greaterThanOrEqualTo(2));
        await service.disposeService();
        await acknowledgements.close();
      },
    );

    test('submission and explicit retry retain the same message id', () async {
      final now = DateTime.utc(2026, 8, 20, 12);
      final repository = _MemoryQueueRepository();
      final directory = _FakeDeviceDirectory([_readyDevice]);
      final acknowledgements = _FakeAcknowledgementGateway();
      final service = SendQueueDeliveryService(
        repository: repository,
        controller: SendQueueController(repository),
        coordinator: _coordinator(
          repository: repository,
          directory: directory,
          sendGateway: _FakeSendGateway((deviceId, message) async {
            scheduleMicrotask(() {
              acknowledgements.add(
                _ack(message.id, WatchAcknowledgementStatus.accepted),
              );
            });
            return const GarminSendResult(
              status: GarminSendStatus.deliveredToTransport,
              requiresAcknowledgement: true,
            );
          }),
          acknowledgements: acknowledgements,
          now: () => now,
        ),
        deviceDirectory: directory,
        backgroundScheduler: _FakeBackgroundScheduler(),
        clock: () => now,
      );

      await service.initialize();
      final submitted = await service.submit(_pointRecord(_id(1), now));
      expect(submitted.status, SendQueueStatus.pending);
      await pumpEventQueue(times: 10);
      final sent = (await repository.readAll()).single;
      expect(sent.status, SendQueueStatus.sent);
      repository.seed(
        sent.copyWith(
          status: SendQueueStatus.failed,
          failure: const SendQueueFailure(
            code: SendQueueFailureCode.deliveryOutcomeUnknown,
            message: 'Unknown.',
            isTransient: false,
          ),
        ),
      );
      final retried = await service.retry(sent.id);

      expect(retried.id, sent.id);
      expect(retried.status, SendQueueStatus.sent);
      await service.disposeService();
      await acknowledgements.close();
    });
  });

  test('retry policy caps exponential delays', () {
    const policy = DeliveryRetryPolicy(
      initialBackoff: Duration(seconds: 10),
      maximumBackoff: Duration(seconds: 40),
    );

    expect(policy.backoffForAttempt(1), const Duration(seconds: 10));
    expect(policy.backoffForAttempt(2), const Duration(seconds: 20));
    expect(policy.backoffForAttempt(3), const Duration(seconds: 40));
    expect(policy.backoffForAttempt(20), const Duration(seconds: 40));
  });
}

SendQueueDeliveryCoordinator _coordinator({
  required _MemoryQueueRepository repository,
  required _FakeDeviceDirectory directory,
  required GarminSendGateway sendGateway,
  required GarminAcknowledgementGateway acknowledgements,
  required DateTime Function() now,
  GarminTransportModeGateway modeGateway =
      const UnsupportedGarminTransportModeGateway(),
}) {
  return SendQueueDeliveryCoordinator(
    repository: repository,
    deviceDirectory: directory,
    sendGateway: sendGateway,
    acknowledgementGateway: acknowledgements,
    transportModeGateway: modeGateway,
    clock: now,
    delay: (_) => Completer<void>().future,
  );
}

class _MemoryQueueRepository implements SendQueueRepository {
  final Map<String, SendQueueRecord> _records = {};
  var closeCount = 0;
  Object? claimFailure;
  Object? transitionFailure;
  void Function()? onClaim;

  void seed(SendQueueRecord record) => _records[record.id] = record;

  @override
  List<QueueStorageDiagnostic> get diagnostics => const [];

  @override
  Future<void> initialize() async {}

  @override
  Future<void> close() async {
    closeCount += 1;
  }

  @override
  Future<SendQueueRecord> enqueue(SendQueueRecord record) async {
    if (_records.containsKey(record.id)) {
      throw const QueueStorageException(
        QueueStorageErrorCode.duplicateMessageId,
        'Duplicate.',
      );
    }
    _records[record.id] = record;
    return record;
  }

  @override
  Future<List<SendQueueRecord>> readAll() async {
    final records = _records.values.toList()
      ..sort((left, right) => right.updatedAt.compareTo(left.updatedAt));
    return List.unmodifiable(records);
  }

  @override
  Future<void> removeQuarantinedRows(
    Set<QueueStorageDiagnosticId> diagnosticIds,
  ) async {}

  @override
  Future<SendQueueRecord?> findById(String messageId) async =>
      _records[messageId];

  @override
  Future<SendQueueRecord?> claimNextEligible(DateTime now) async {
    final eligible =
        _records.values
            .where(
              (record) =>
                  record.status == SendQueueStatus.pending &&
                  (record.nextAttemptAt == null ||
                      !record.nextAttemptAt!.isAfter(now)),
            )
            .toList()
          ..sort((left, right) => left.createdAt.compareTo(right.createdAt));
    if (eligible.isEmpty) return null;
    return claimPending(eligible.first.id, now);
  }

  @override
  Future<SendQueueRecord?> claimPending(
    String messageId,
    DateTime now, {
    bool ignoreSchedule = false,
    DateTime? acknowledgementDeadline,
  }) async {
    onClaim?.call();
    final error = claimFailure;
    if (error != null) throw error;
    final record = _records[messageId];
    if (record == null || record.status != SendQueueStatus.pending) return null;
    if (!ignoreSchedule && record.nextAttemptAt?.isAfter(now) == true) {
      return null;
    }
    final claimed = record.copyWith(
      status: SendQueueStatus.sending,
      updatedAt: now,
      attemptCount: record.attemptCount + 1,
      acknowledgementDeadline: acknowledgementDeadline,
      clearNextAttemptAt: true,
    );
    _records[messageId] = claimed;
    return claimed;
  }

  @override
  Future<SendQueueRecord> saveTransition(
    SendQueueRecord record, {
    required Set<SendQueueStatus> expectedStatuses,
    SendQueueRecord? expectedRecord,
  }) async {
    final error = transitionFailure;
    if (error != null) throw error;
    final current = _records[record.id];
    if (current == null ||
        !expectedStatuses.contains(current.status) ||
        (expectedRecord != null &&
            (current.attemptCount != expectedRecord.attemptCount ||
                current.updatedAt != expectedRecord.updatedAt ||
                current.acknowledgementDeadline !=
                    expectedRecord.acknowledgementDeadline))) {
      throw const QueueStorageException(
        QueueStorageErrorCode.invalidTransition,
        'Invalid transition.',
      );
    }
    _records[record.id] = record;
    return record;
  }

  @override
  Future<SendQueueRecord> retryFailed(String messageId, DateTime now) async {
    final record = _records[messageId];
    if (record == null || record.status != SendQueueStatus.failed) {
      throw const QueueStorageException(
        QueueStorageErrorCode.invalidTransition,
        'Not failed.',
      );
    }
    final retried = record.copyWith(
      status: SendQueueStatus.pending,
      updatedAt: now,
      clearFailure: true,
      clearNextAttemptAt: true,
      clearAcknowledgementDeadline: true,
    );
    _records[messageId] = retried;
    return retried;
  }
}

class _FakeDeviceDirectory extends ChangeNotifier
    implements DeviceDirectoryController {
  _FakeDeviceDirectory(
    this._devices, {
    List<DeviceRefreshResult> hydrationResults = const [],
  }) : _hydrationResults = List.of(hydrationResults);

  List<GarminDevice> _devices;
  final List<DeviceRefreshResult> _hydrationResults;
  var hydrationCallCount = 0;

  void replaceDevices(List<GarminDevice> devices) {
    _devices = devices;
    notifyListeners();
  }

  @override
  List<GarminDevice> get devices => List.unmodifiable(_devices);

  @override
  GarminDeviceId? get defaultDeviceId => _devices.firstOrNull?.id;

  @override
  GarminConnectionMode get transportMode => GarminConnectionMode.wireless;

  @override
  bool get isTransportTransitioning => false;

  @override
  DeviceDirectoryEmptyReason? get emptyReason => null;

  @override
  GarminDiscoveryError? get lastRefreshError => null;

  @override
  Future<DeviceRefreshResult> hydrateTransport() async {
    hydrationCallCount += 1;
    final result = _hydrationResults.isEmpty
        ? DeviceRefreshSuccess(devices)
        : _hydrationResults.removeAt(0);
    if (result is DeviceRefreshSuccess) {
      replaceDevices(result.devices);
    }
    return result;
  }

  @override
  Future<DeviceRefreshResult> refreshDevices() async =>
      DeviceRefreshSuccess(devices);

  @override
  SendTargetResolution resolveSendTarget() =>
      _devices.firstOrNull?.isReady == true
      ? SendTargetReady(_devices.first)
      : const SendTargetUnavailable(
          SendTargetUnavailableReason.defaultDeviceOffline,
        );

  @override
  Future<void> setDefaultDevice(GarminDeviceId id) async {}
}

class _FakeSendGateway implements GarminSendGateway {
  _FakeSendGateway(this._send);

  factory _FakeSendGateway.success({bool requiresAcknowledgement = false}) {
    return _FakeSendGateway((deviceId, message) async {
      return GarminSendResult(
        status: GarminSendStatus.deliveredToTransport,
        requiresAcknowledgement: requiresAcknowledgement,
      );
    });
  }

  final Future<GarminSendResult> Function(
    GarminDeviceId deviceId,
    MessageEnvelope message,
  )
  _send;
  var callCount = 0;
  final List<GarminTransportAdmission?> admissions = [];

  @override
  Future<GarminSendResult> sendMessage({
    required GarminDeviceId deviceId,
    required MessageEnvelope message,
    GarminTransportAdmission? admission,
  }) {
    callCount += 1;
    admissions.add(admission);
    return _send(deviceId, message);
  }
}

class _FakeAcknowledgementGateway implements GarminAcknowledgementGateway {
  final StreamController<GarminAcknowledgementEvent> _controller =
      StreamController<GarminAcknowledgementEvent>.broadcast();

  void add(WatchAcknowledgement acknowledgement) {
    _controller.add(GarminAcknowledgementReceived(acknowledgement));
  }

  void addDiagnostic(GarminAcknowledgementDiagnostic diagnostic) =>
      _controller.add(diagnostic);

  Future<void> close() => _controller.close();

  @override
  Stream<WatchAcknowledgement> get acknowledgements => _controller.stream
      .where((event) => event is GarminAcknowledgementReceived)
      .cast<GarminAcknowledgementReceived>()
      .map((event) => event.acknowledgement);

  @override
  Stream<GarminAcknowledgementDiagnostic> get diagnostics => _controller.stream
      .where((event) => event is GarminAcknowledgementDiagnostic)
      .cast<GarminAcknowledgementDiagnostic>();

  @override
  Stream<GarminAcknowledgementEvent> get events => _controller.stream;
}

GarminDevice _sessionDevice(GarminConnectionMode mode, int generation) {
  return GarminDevice(
    id: GarminDeviceId(
      mode == GarminConnectionMode.wireless
          ? 'physical:12345'
          : 'tethered:12345',
    ),
    name: mode == GarminConnectionMode.wireless ? 'Watch' : 'Simulator',
    reachability: DeviceReachability.reachable,
    companionInstallState: mode == GarminConnectionMode.wireless
        ? CompanionInstallState.installed
        : CompanionInstallState.unknown,
    transportMode: mode,
    sessionGeneration: generation,
    transportEndpointReady: true,
  );
}

class _LeaseModeGateway implements GarminTransportModeGateway {
  _LeaseModeGateway(GarminTransportSession session, this.clock)
    : state = GarminTransportState(session: session, isTransitioning: false);

  final DateTime Function() clock;
  GarminTransportState state;
  final active = <GarminTransportAdmission, DateTime>{};
  final released = <GarminTransportAdmission>[];
  Future<void> Function()? onAcquire;
  Future<void> Function(GarminTransportAdmission)? onRelease;
  var _tokenCount = 0;
  GarminConnectionMode? _nextMode;
  Completer<GarminTransportState>? _switching;

  @override
  bool get isSupported => true;

  @override
  Future<GarminTransportState> getState() async => state;

  @override
  Stream<GarminTransportState> get stateUpdates => const Stream.empty();

  @override
  Future<GarminTransportState> setMode(GarminConnectionMode mode) {
    state = GarminTransportState(session: state.session, isTransitioning: true);
    _nextMode = mode;
    final switching = Completer<GarminTransportState>();
    _switching = switching;
    expire();
    return switching.future;
  }

  @override
  Future<GarminTransportAdmission?> acquireAdmission({
    required GarminDeviceId deviceId,
    required GarminTransportSession session,
    required String messageId,
    required DateTime deadline,
  }) async {
    expire();
    if (state.isTransitioning ||
        state.session != session ||
        !deadline.isAfter(clock())) {
      return null;
    }
    final admission = (
      session: session,
      deviceId: deviceId,
      messageId: messageId,
      token: '${++_tokenCount}',
    );
    active[admission] = deadline;
    await onAcquire?.call();
    return admission;
  }

  @override
  Future<bool> updateAdmissionDeadline(
    GarminTransportAdmission admission,
    DateTime deadline,
  ) async {
    expire();
    if (!active.containsKey(admission) || !deadline.isAfter(clock())) {
      return false;
    }
    active[admission] = deadline;
    return true;
  }

  @override
  Future<bool> releaseAdmission(GarminTransportAdmission admission) async {
    await onRelease?.call(admission);
    expire();
    if (active.remove(admission) == null) return false;
    released.add(admission);
    expire();
    return true;
  }

  void expire() {
    active.removeWhere((_, deadline) => !deadline.isAfter(clock()));
    final nextMode = _nextMode;
    if (active.isEmpty && nextMode != null) {
      state = GarminTransportState(
        session: (mode: nextMode, generation: state.session.generation + 1),
        isTransitioning: false,
      );
      _switching!.complete(state);
      _nextMode = null;
      _switching = null;
    }
  }
}

class _FakeBackgroundScheduler implements BackgroundSendScheduler {
  _FakeBackgroundScheduler({this.reconcileError});

  final Object? reconcileError;
  var reconcileCount = 0;

  @override
  BackgroundSchedulingError? get lastError => null;

  @override
  BackgroundSendPlatform get platform => BackgroundSendPlatform.android;

  @override
  Future<BackgroundSchedulingResult> initialize() async =>
      const BackgroundSchedulingResult.cancelled();

  @override
  Future<BackgroundSchedulingResult> reconcile({
    required bool hasRetryableWork,
    required DateTime? nextWakeUpAt,
    required DateTime now,
  }) async {
    reconcileCount += 1;
    final error = reconcileError;
    if (error != null) throw error;
    return hasRetryableWork
        ? const BackgroundSchedulingResult.scheduled()
        : const BackgroundSchedulingResult.cancelled();
  }
}

SendQueueRecord _pointRecord(
  String id,
  DateTime now, {
  GarminDeviceId deviceId = const GarminDeviceId('physical:123'),
}) {
  return SendQueueRecord.pending(
    message: MessageEnvelope(
      id: id,
      kind: MessageKind.point,
      createdAt: now,
      payload: const PointPayload(
        intent: PointIntent.navigate,
        latitude: 52.52,
        longitude: 13.405,
        label: 'Point',
      ),
    ),
    createdAt: now,
    deviceId: deviceId,
  );
}

WatchAcknowledgement _ack(
  String messageId,
  WatchAcknowledgementStatus status, {
  String acknowledgementId = '01HX7Y8Z9ABCDEFGHJKMNPQS9X',
}) {
  return WatchAcknowledgement(
    id: acknowledgementId,
    ackFor: messageId,
    status: status,
    receivedAt: DateTime.utc(2026, 8, 20, 12, 0, 1),
    reason: status == WatchAcknowledgementStatus.retryable ? 'Busy.' : null,
  );
}

String _id(int suffix) => '01HX7Y8Z9ABCDEFGHJKMNPQS${suffix}X';

const _readyDevice = GarminDevice(
  id: GarminDeviceId('physical:123'),
  name: 'Ready watch',
  reachability: DeviceReachability.reachable,
  companionInstallState: CompanionInstallState.installed,
);

const _unknownDevice = GarminDevice(
  id: GarminDeviceId('physical:123'),
  name: 'Known watch awaiting hydration',
  reachability: DeviceReachability.unknown,
  companionInstallState: CompanionInstallState.installed,
);

const _offlineDevice = GarminDevice(
  id: GarminDeviceId('physical:123'),
  name: 'Offline watch',
  reachability: DeviceReachability.offline,
  companionInstallState: CompanionInstallState.installed,
);

const _missingCompanionDevice = GarminDevice(
  id: GarminDeviceId('physical:456'),
  name: 'Missing companion',
  reachability: DeviceReachability.reachable,
  companionInstallState: CompanionInstallState.missing,
);
