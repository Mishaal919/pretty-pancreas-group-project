const request = require('supertest');
const { createApp } = require('../app');

describe('Task Tracker Frontend', () => {
  let app;

  beforeEach(() => {
    app = createApp();
  });

  it('GET /health returns 200 ok', async () => {
    const res = await request(app).get('/health');
    expect(res.statusCode).toBe(200);
    expect(res.body.status).toBe('ok');
    expect(res.body.service).toBe('frontend');
  });

  it('GET / serves the Task Tracker HTML page', async () => {
    const res = await request(app).get('/');
    expect(res.statusCode).toBe(200);
    expect(res.text).toContain('Task Tracker');
  });

  it('GET /unknown-route falls back to index.html', async () => {
    const res = await request(app).get('/unknown-route');
    expect(res.statusCode).toBe(200);
    expect(res.text).toContain('Task Tracker');
  });

  it('proxies /api/tasks and returns 502 if upstream fails', async () => {
    global.fetch = jest.fn().mockRejectedValue(new Error('ECONNREFUSED'));
    const res = await request(app).get('/api/tasks');
    expect(res.statusCode).toBe(502);
    expect(res.body.error).toBe('Upstream API unavailable');
  });

  it('proxies GET /api/tasks successfully when upstream responds', async () => {
    global.fetch = jest.fn().mockResolvedValue({
      status: 200,
      headers: { get: () => 'application/json' },
      text: async () => JSON.stringify({ tasks: [{ id: 1, title: 'Demo', completed: false }] }),
    });
    const res = await request(app).get('/api/tasks');
    expect(res.statusCode).toBe(200);
    expect(res.body.tasks).toHaveLength(1);
  });

  it('proxies POST /api/tasks with JSON body', async () => {
    global.fetch = jest.fn().mockResolvedValue({
      status: 201,
      headers: { get: () => null },
      text: async () => JSON.stringify({ task: { id: 2, title: 'New' } }),
    });
    const res = await request(app).post('/api/tasks').send({ title: 'New' });
    expect(res.statusCode).toBe(201);
    expect(global.fetch).toHaveBeenCalledWith(
      expect.stringContaining('/api/tasks'),
      expect.objectContaining({ method: 'POST', body: JSON.stringify({ title: 'New' }) })
    );
  });
});
