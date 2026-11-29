const { createApp } = require('./app');

const PORT = Number.parseInt(process.env.PORT || '3000', 10);
const app = createApp();

app.listen(PORT, '0.0.0.0', () => {
  console.log(`Frontend service listening on port ${PORT}`);
});
