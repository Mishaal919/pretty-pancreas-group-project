const path = require('path');
const express = require('express');
const helmet = require('helmet');

function createApp(apiUrl = process.env.API_URL || 'http://api:3001') {
  const app = express();

  app.use(
    helmet({
      contentSecurityPolicy: false,
    })
  );
  app.use(express.json({ limit: '100kb' }));

  app.get('/health', (_req, res) => {
    return res.status(200).json({
      status: 'ok',
      service: 'frontend',
      version: process.env.APP_VERSION || '1.0.0',
      timestamp: new Date().toISOString(),
    });
  });

  // Proxy /api/* to the backend API service for local Docker Compose single-port access
  app.use('/api', async (req, res) => {
    const targetUrl = `${apiUrl}/api${req.url}`;
    try {
      const fetchOptions = {
        method: req.method,
        headers: { 'Content-Type': 'application/json' },
      };
      if (!['GET', 'HEAD'].includes(req.method) && req.body) {
        fetchOptions.body = JSON.stringify(req.body);
      }

      const upstream = await fetch(targetUrl, fetchOptions);
      const data = await upstream.text();
      res.status(upstream.status);
      res.setHeader('Content-Type', upstream.headers.get('content-type') || 'application/json');
      return res.send(data);
    } catch (err) {
      console.error('API proxy error:', err.message);
      return res.status(502).json({ error: 'Upstream API unavailable' });
    }
  });

  app.use(express.static(path.join(__dirname, '..', 'public')));

  app.get('*', (_req, res) => {
    res.sendFile(path.join(__dirname, '..', 'public', 'index.html'));
  });

  return app;
}

module.exports = { createApp };
