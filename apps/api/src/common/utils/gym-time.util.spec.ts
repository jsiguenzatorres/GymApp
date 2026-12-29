import {
  endOfGymDay,
  endOfGymMonth,
  gymNow,
  startOfGymDay,
  startOfGymMonth,
  startOfGymWeek,
} from './gym-time.util';

describe('gym-time', () => {
  afterEach(() => jest.useRealTimers());

  it('de noche en El Salvador sigue siendo el mismo día aunque en UTC ya sea el siguiente', () => {
    jest.useFakeTimers({ now: new Date('2026-03-02T03:30:00Z') });

    expect(gymNow().toISOString()).toBe('2026-03-01T21:30:00.000Z');
    expect(startOfGymDay().toISOString()).toBe('2026-03-01T00:00:00.000Z');
    expect(endOfGymDay().toISOString()).toBe('2026-03-01T23:59:59.999Z');
  });

  it('calcula los límites del mes, incluido febrero bisiesto', () => {
    const d = new Date('2028-02-10T15:00:00Z');

    expect(startOfGymMonth(d).toISOString()).toBe('2028-02-01T00:00:00.000Z');
    expect(endOfGymMonth(d).toISOString()).toBe('2028-02-29T23:59:59.999Z');
  });

  it('calcula el inicio de semana en domingo o lunes', () => {
    const domingo = new Date('2026-03-01T10:00:00Z');

    expect(startOfGymWeek(domingo, 0).toISOString()).toBe('2026-03-01T00:00:00.000Z');
    expect(startOfGymWeek(domingo, 1).toISOString()).toBe('2026-02-23T00:00:00.000Z');
  });
});
