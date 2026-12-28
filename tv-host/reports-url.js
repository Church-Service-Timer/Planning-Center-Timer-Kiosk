'use strict';

// Where kiosks send anonymous usage and crash reports: the address of the
// Worker in cloudflare/reports, ending in /v1. Empty turns the whole feature
// off and hides its settings. See docs/REPORTS.md.
module.exports = 'https://reports.churchservicetimer.com/v1';
