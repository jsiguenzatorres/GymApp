import { ForbiddenException } from '@nestjs/common';
import { ConfigService } from '@nestjs/config';
import { EventEmitter2 } from '@nestjs/event-emitter';
import { PrismaService } from '../database/prisma.service';
import { AccessService, QrPayload } from './access.service';

const GYM = 'gym-1';
const MEMBER = { id: 'member-1', first_name: 'Ana', last_name: 'López' };

function setup(secret = 'test-secret') {
  const prisma = {
    member: { findFirst: jest.fn().mockResolvedValue(MEMBER) },
    membership: { findFirst: jest.fn().mockResolvedValue({ id: 'membership-1' }) },
    accessLog: {
      findFirst: jest.fn().mockResolvedValue(null),
      create: jest.fn().mockResolvedValue({}),
    },
  };
  const events = { emit: jest.fn() };
  const service = new AccessService(
    prisma as unknown as PrismaService,
    { get: () => secret } as unknown as ConfigService,
    events as unknown as EventEmitter2,
  );
  return { service, prisma, events };
}

describe('AccessService — QR', () => {
  afterEach(() => jest.useRealTimers());

  it('concede acceso con un QR recién generado y registra el check-in', async () => {
    const { service, prisma, events } = setup();
    const { payload } = await service.generateQrCode(GYM, MEMBER.id);

    const res = await service.validateQrCode(GYM, payload);

    expect(res).toMatchObject({ result: 'GRANTED', memberId: MEMBER.id });
    expect(events.emit).toHaveBeenCalledWith('member.checked_in', {
      gymId: GYM,
      memberId: MEMBER.id,
    });
    expect(prisma.accessLog.create.mock.calls[0][0].data).toMatchObject({
      gym_id: GYM,
      result: 'GRANTED',
    });
  });

  it('rechaza un QR vencido a los 60 segundos', async () => {
    jest.useFakeTimers({ now: new Date('2026-01-01T12:00:00Z'), doNotFake: ['nextTick'] });
    const { service } = setup();
    const { payload } = await service.generateQrCode(GYM, MEMBER.id);

    jest.setSystemTime(new Date('2026-01-01T12:01:00.001Z'));

    expect((await service.validateQrCode(GYM, payload)).result).toBe('DENIED_EXPIRED');
  });

  it.each<[string, Partial<QrPayload>]>([
    ['otro miembro', { mid: 'member-2' }],
    ['una vigencia extendida', { exp: Date.now() + 86_400_000 }],
  ])('rechaza un QR alterado con %s', async (_caso, cambio) => {
    const { service, events } = setup();
    const { payload } = await service.generateQrCode(GYM, MEMBER.id);
    const alterado = JSON.stringify({ ...JSON.parse(payload), ...cambio });

    expect((await service.validateQrCode(GYM, alterado)).result).toBe('DENIED_INVALID');
    expect(events.emit).not.toHaveBeenCalled();
  });

  it('rechaza un QR firmado con otro secreto', async () => {
    const { payload } = await setup('otro-secreto').service.generateQrCode(GYM, MEMBER.id);

    expect((await setup().service.validateQrCode(GYM, payload)).result).toBe('DENIED_INVALID');
  });

  it('rechaza un QR de otro gym', async () => {
    const { service } = setup();
    const { payload } = await service.generateQrCode('gym-2', MEMBER.id);

    expect((await service.validateQrCode(GYM, payload)).result).toBe('DENIED_INVALID');
  });

  it('rechaza un QR ya utilizado', async () => {
    const { service, prisma } = setup();
    const { payload } = await service.generateQrCode(GYM, MEMBER.id);
    prisma.accessLog.findFirst.mockResolvedValue({ id: 'log-1' });

    expect((await service.validateQrCode(GYM, payload)).result).toBe('DENIED_REPLAY');
  });

  it('rechaza contenido que no es un QR de GymApp', async () => {
    expect((await setup().service.validateQrCode(GYM, 'hola')).result).toBe('DENIED_INVALID');
  });

  it('sin membresía vigente no genera QR ni concede acceso', async () => {
    const { service, prisma } = setup();
    const { payload } = await service.generateQrCode(GYM, MEMBER.id);
    prisma.membership.findFirst.mockResolvedValue(null);

    await expect(service.generateQrCode(GYM, MEMBER.id)).rejects.toThrow(ForbiddenException);
    expect((await service.validateQrCode(GYM, payload)).result).toBe('DENIED_NO_MEMBERSHIP');
  });
});
