import http from 'k6/http';
import { check, sleep } from 'k6';

export const options = {
  stages: [
    { duration: '1m', target: 30 },  // Ramp up to 30 virtual users
    { duration: '3m', target: 80 },  // Sustain high load to trigger ASG scale-out
    { duration: '1m', target: 0 },   // Ramp down to observe scale-in
  ],
  thresholds: {
    http_req_failed: ['rate<0.05'],
    http_req_duration: ['p(95)<1500'],
  },
};

const BASE_URL = __ENV.ALB_URL || 'http://localhost:3000';

export default function () {
  const healthRes = http.get(`${BASE_URL}/api/health`);
  check(healthRes, {
    'api health is 200': (r) => r.status === 200,
  });

  const tasksRes = http.get(`${BASE_URL}/api/tasks`);
  check(tasksRes, {
    'tasks list is 200': (r) => r.status === 200,
  });

  sleep(0.2);
}
