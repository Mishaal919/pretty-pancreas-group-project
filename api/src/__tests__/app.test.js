const request = require('supertest');
const { createApp } = require('../app');
const db = require('../db');

jest.mock('../db', () => {
  const mockQuery = jest.fn();
  return {
    getPool: jest.fn(() => ({ query: mockQuery })),
    checkDbHealth: jest.fn(),
    initDb: jest.fn(),
    __mockQuery: mockQuery,
  };
});

describe('Task Tracker API', () => {
  let app;

  beforeEach(() => {
    app = createApp();
    jest.clearAllMocks();
  });

  describe('GET /health and /api/health', () => {
    it('returns 200 when database is healthy', async () => {
      db.checkDbHealth.mockResolvedValue(true);
      const res = await request(app).get('/api/health');
      expect(res.statusCode).toBe(200);
      expect(res.body.status).toBe('ok');
      expect(res.body.service).toBe('api');
    });

    it('returns 503 when database is unavailable', async () => {
      db.checkDbHealth.mockRejectedValue(new Error('connection refused'));
      const res = await request(app).get('/health');
      expect(res.statusCode).toBe(503);
      expect(res.body.status).toBe('error');
    });
  });

  describe('GET /api/tasks', () => {
    it('returns list of tasks', async () => {
      db.__mockQuery.mockResolvedValue({
        rows: [{ id: 1, title: 'Ship DevSecOps pipeline', completed: false }],
      });
      const res = await request(app).get('/api/tasks');
      expect(res.statusCode).toBe(200);
      expect(res.body.tasks).toHaveLength(1);
      expect(res.body.tasks[0].title).toBe('Ship DevSecOps pipeline');
    });

    it('returns 500 on database error', async () => {
      db.__mockQuery.mockRejectedValue(new Error('query failed'));
      const res = await request(app).get('/api/tasks');
      expect(res.statusCode).toBe(500);
    });
  });

  describe('POST /api/tasks', () => {
    it('creates a new task', async () => {
      db.__mockQuery.mockResolvedValue({
        rows: [{ id: 2, title: 'Configure ALB', completed: false }],
      });
      const res = await request(app).post('/api/tasks').send({ title: 'Configure ALB' });
      expect(res.statusCode).toBe(201);
      expect(res.body.task.id).toBe(2);
    });

    it('returns 400 when title is missing or empty', async () => {
      const res = await request(app).post('/api/tasks').send({ title: '   ' });
      expect(res.statusCode).toBe(400);
    });
  });

  describe('PATCH /api/tasks/:id', () => {
    it('updates task completion status', async () => {
      db.__mockQuery
        .mockResolvedValueOnce({ rows: [{ id: 1, title: 'Test', completed: false }] })
        .mockResolvedValueOnce({ rows: [{ id: 1, title: 'Test', completed: true }] });

      const res = await request(app).patch('/api/tasks/1').send({ completed: true });
      expect(res.statusCode).toBe(200);
      expect(res.body.task.completed).toBe(true);
    });

    it('returns 400 on invalid id', async () => {
      const res = await request(app).patch('/api/tasks/abc').send({ completed: true });
      expect(res.statusCode).toBe(400);
    });

    it('returns 404 when task does not exist', async () => {
      db.__mockQuery.mockResolvedValueOnce({ rows: [] });
      const res = await request(app).patch('/api/tasks/999').send({ completed: true });
      expect(res.statusCode).toBe(404);
    });
  });

  describe('DELETE /api/tasks/:id', () => {
    it('deletes an existing task', async () => {
      db.__mockQuery.mockResolvedValue({ rows: [{ id: 1 }] });
      const res = await request(app).delete('/api/tasks/1');
      expect(res.statusCode).toBe(200);
      expect(res.body.deleted).toBe(true);
    });

    it('returns 404 when task does not exist', async () => {
      db.__mockQuery.mockResolvedValue({ rows: [] });
      const res = await request(app).delete('/api/tasks/999');
      expect(res.statusCode).toBe(404);
    });
  });
});
