/** Stands in for the relay of the app bundle: copies bytes between Chrome and the app's socket. */
import { connect } from "node:net";

const app = connect(process.argv[2]!);
app.on("error", () => process.exit(1));
app.on("close", () => process.exit());
process.stdin.pipe(app);
app.pipe(process.stdout);
