jest.mock('pg', () => {
  const query = jest.fn();
  const Pool = jest.fn(() => ({ query }));
  return { Pool, __mockQuery: query };
});

const pg = require('pg');
const { getPool, initDb, checkDbHealth } = require('../db');

describe('Database module', () => {
  beforeEach(() => {
    jest.clearAllMocks();
  });

  it('getPool creates and reuses a pg Pool', () => {
    const p1 = getPool();
    const p2 = getPool();
    expect(p1).toBe(p2);
    expect(pg.Pool).toHaveBeenCalledTimes(1);
  });

  it('initDb executes CREATE TABLE IF NOT EXISTS tasks', async () => {
    pg.__mockQuery.mockResolvedValue({ rows: [] });
    await initDb();
    expect(pg.__mockQuery).toHaveBeenCalledWith(
      expect.stringContaining('CREATE TABLE IF NOT EXISTS tasks')
    );
  });

  it('checkDbHealth executes SELECT 1 and returns true', async () => {
    pg.__mockQuery.mockResolvedValue({ rows: [{ '?column?': 1 }] });
    const healthy = await checkDbHealth();
    expect(healthy).toBe(true);
    expect(pg.__mockQuery).toHaveBeenCalledWith('SELECT 1');
  });
});
