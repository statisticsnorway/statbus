/**
 * A script for the development server only, run first in <head>: React's development build records
 * Server Components timings with performance.measure, and sometimes gives it an end before 0. Firefox
 * rejects that ("Performance.measure: Given attribute end cannot be negative", Chrome: "cannot have a
 * negative time stamp"), and the thrown error reaches the app's error boundary, so a page opened in a
 * new tab showed "Something went wrong" until reloaded (https://github.com/vercel/next.js/issues/86060). The script lets only
 * that rejection pass silently; every other error from performance.measure is thrown as before.
 * Production builds have no such timings, and the layout leaves the script out of them.
 */
export const DEV_PERFORMANCE_MEASURE_GUARD = `(function () {
  var measure = performance.measure.bind(performance);
  performance.measure = function () {
    try {
      return measure.apply(null, arguments);
    } catch (e) {
      if (e && /negative/i.test(String(e.message))) return undefined;
      throw e;
    }
  };
})();`;
