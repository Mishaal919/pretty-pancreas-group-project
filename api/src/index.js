const { createApp } = require('./app');
const { initDb } = require('./db');

const PORT = Number.parseInt(process.env.PORT || '3001', 10);

async function start() {
  let retries = 5;
  while (retries > 0) {
    try {
      await initDb();
      console.log('Database initialized successfully');
      break;
    } catch (err) {
      retries -= 1;
      console.warn(`Database not ready (${err.message}), retries left: ${retries}`);
      if (retries === 0) {
        console.error('Could not connect to database on startup, starting API anyway');
      } else {
        await new Promise((resolve) => setTimeout(resolve, 2000));
      }
    }
  }

  const app = createApp();
  app.listen(PORT, '0.0.0.0', () => {
    console.log(`API service listening on port ${PORT}`);
  });
}

start();
