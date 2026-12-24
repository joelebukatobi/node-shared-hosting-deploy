// cPanel's "Setup Node.js App" and Passenger start the app from this file.
require('dotenv').config();

const { createServer } = require('./src/server');

const port = process.env.PORT || 3000;
createServer().listen(port, () => {
  console.log(`Listening on ${port} (${process.env.NODE_ENV || 'development'})`);
});
