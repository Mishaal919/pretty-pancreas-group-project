const express = require('express');
const cors = require('cors');
const helmet = require('helmet');
const { getPool, checkDbHealth } = require('./db');

function createApp() {
  const app = express();

  app.use(helmet());
  app.use(cors());
  app.use(express.json({ limit: '100kb' }));

  const healthHandler = async (_req, res) => {
    try {
      await checkDbHealth();
      return res.status(200).json({
        status: 'ok',
        service: 'api',
        version: process.env.APP_VERSION || '1.0.0',
        timestamp: new Date().toISOString(),
      });
    } catch (err) {
      console.error('Health check failed:', err.message);
      return res.status(503).json({
        status: 'error',
        service: 'api',
        error: 'Database unavailable',
      });
    }
  };

  app.get('/health', healthHandler);
  app.get('/api/health', healthHandler);

  app.get('/api/tasks', async (_req, res) => {
    try {
      const { rows } = await getPool().query(
        'SELECT id, title, completed, created_at FROM tasks ORDER BY id DESC'
      );
      return res.status(200).json({ tasks: rows });
    } catch (err) {
      console.error('Error fetching tasks:', err.message);
      return res.status(500).json({ error: 'Failed to fetch tasks' });
    }
  });

  app.post('/api/tasks', async (req, res) => {
    const { title } = req.body || {};
    if (typeof title !== 'string' || title.trim().length === 0) {
      return res.status(400).json({ error: 'Task title is required' });
    }

    const cleanTitle = title.trim().slice(0, 255);
    try {
      const { rows } = await getPool().query(
        'INSERT INTO tasks (title) VALUES ($1) RETURNING id, title, completed, created_at',
        [cleanTitle]
      );
      return res.status(201).json({ task: rows[0] });
    } catch (err) {
      console.error('Error creating task:', err.message);
      return res.status(500).json({ error: 'Failed to create task' });
    }
  });

  app.patch('/api/tasks/:id', async (req, res) => {
    const id = Number.parseInt(req.params.id, 10);
    if (Number.isNaN(id) || id <= 0) {
      return res.status(400).json({ error: 'Invalid task id' });
    }

    const { completed, title } = req.body || {};
    if (typeof completed !== 'boolean' && typeof title !== 'string') {
      return res.status(400).json({ error: 'Provide completed (boolean) or title (string)' });
    }

    try {
      const existing = await getPool().query(
        'SELECT id, title, completed FROM tasks WHERE id = $1',
        [id]
      );
      if (existing.rows.length === 0) {
        return res.status(404).json({ error: 'Task not found' });
      }

      const nextTitle =
        typeof title === 'string' && title.trim().length > 0
          ? title.trim().slice(0, 255)
          : existing.rows[0].title;
      const nextCompleted = typeof completed === 'boolean' ? completed : existing.rows[0].completed;

      const { rows } = await getPool().query(
        'UPDATE tasks SET title = $1, completed = $2 WHERE id = $3 RETURNING id, title, completed, created_at',
        [nextTitle, nextCompleted, id]
      );
      return res.status(200).json({ task: rows[0] });
    } catch (err) {
      console.error('Error updating task:', err.message);
      return res.status(500).json({ error: 'Failed to update task' });
    }
  });

  app.delete('/api/tasks/:id', async (req, res) => {
    const id = Number.parseInt(req.params.id, 10);
    if (Number.isNaN(id) || id <= 0) {
      return res.status(400).json({ error: 'Invalid task id' });
    }

    try {
      const result = await getPool().query('DELETE FROM tasks WHERE id = $1 RETURNING id', [id]);
      if (result.rows.length === 0) {
        return res.status(404).json({ error: 'Task not found' });
      }
      return res.status(200).json({ deleted: true, id });
    } catch (err) {
      console.error('Error deleting task:', err.message);
      return res.status(500).json({ error: 'Failed to delete task' });
    }
  });

  return app;
}

module.exports = { createApp };
