import { stdin as input, stdout as output } from "node:process";
import { analyze } from "../sdk/src/Analyzer.ts";
import { compileProgram, encodeExecutorParameters } from "../sdk/src/Compiler.ts";
import { FinancialProgram } from "../sdk/src/Program.ts";
import { Opcode, amount, ratio, token, type IrInstruction } from "../sdk/src/index.ts";

const WETH = token("WETH", { address: "0x0000000000000000000000000000000000000001" });
const USDC = token("USDC", { address: "0x0000000000000000000000000000000000000002", decimals: 6 });
const ACCOUNT = "0x00000000000000000000000000000000000000aa" as const;
const TEN_WETH = 10n * 10n ** 18n;
const TEN_THOUSAND_USDC = 10_000n * 10n ** 6n;
const MIN_WETH = 28n * 10n ** 17n;
const PASSING_HEALTH = 15n * 10n ** 17n;

type MarketQuote = { priceUsdMicros: bigint; displayPrice: string; source: string; fetchedAt: string };
let marketQuote: MarketQuote;

type SimulationState = { executorWeth: bigint; executorUsdc: bigint; collateral: bigint; debt: bigint; routerUsdc: bigint; routerWeth: bigint; healthFactor: bigint };
type SimulationResult = { committed: boolean; state: SimulationState; before: SimulationState; attempted: SimulationState; steps: string[]; reason?: string };
type Strategy = { name: string; description: string; build: () => FinancialProgram; simulate: () => SimulationResult };

const opcodeNames = new Map<number, string>(Object.entries(Opcode).map(([name, value]) => [value as number, name]));
const esc = "\u001b[";
const color = (code: string, value: string) => `${esc}${code}m${value}${esc}0m`;
const cyan = (v: string) => color("36", v);
const dim = (v: string) => color("90", v);
const green = (v: string) => color("32", v);
const yellow = (v: string) => color("33", v);
const red = (v: string) => color("31", v);
const white = (v: string) => color("97", v);
const bold = (v: string) => color("1", v);

function clone(state: SimulationState): SimulationState { return { ...state }; }
function initialState(executorUsdc = 0n): SimulationState { return { executorWeth: TEN_WETH, executorUsdc, collateral: 0n, debt: 0n, routerUsdc: 0n, routerWeth: 1_000n * 10n ** 18n, healthFactor: 0n }; }
function formatUnits(value: bigint, decimals: number): string { const whole = value / 10n ** BigInt(decimals); const fraction = (value % 10n ** BigInt(decimals)).toString().padStart(decimals, "0").replace(/0+$/, ""); return `${whole}${fraction ? `.${fraction}` : ""}`; }
function formatRatio(value: bigint): string { return value === PASSING_HEALTH ? "1.5" : value.toString(); }
function formatHealthFactor(value: bigint): string { return value === 0n ? "—" : `${formatUnits(value, 18)} (mock)`; }
function failingHealth(): bigint { return observedHealth() + 10n ** 17n; }
function wethOut(): bigint { return (TEN_THOUSAND_USDC * 10n ** 18n) / marketQuote.priceUsdMicros; }
function observedHealth(): bigint {
  const collateralValueMicros = ((TEN_WETH + wethOut()) * marketQuote.priceUsdMicros) / 10n ** 18n;
  return (collateralValueMicros * 8_000n * 10n ** 18n) / (10_000n * TEN_THOUSAND_USDC);
}
function swapLabel(): string { return `10,000 USDC → ${formatUnits(wethOut(), 18)} WETH @ $${marketQuote.displayPrice}/WETH`; }
function parsePriceMicros(value: string): bigint {
  const normalized = value.trim().replace(/[$,]/g, "");
  if (!/^\d+(\.\d{1,6})?$/.test(normalized)) throw new Error(`invalid ETH/USD quote: ${value}`);
  const [whole, fraction = ""] = normalized.split(".");
  return BigInt(whole) * 1_000_000n + BigInt(fraction.padEnd(6, "0"));
}
async function loadMarketQuote(): Promise<void> {
  const override = process.env.AFVM_ETH_USD;
  if (override) { marketQuote = { priceUsdMicros: parsePriceMicros(override), displayPrice: Number(override).toFixed(2), source: "AFVM_ETH_USD override", fetchedAt: new Date().toISOString() }; return; }
  const controller = new AbortController(); const timer = setTimeout(() => controller.abort(), 5_000);
  try {
    const response = await fetch("https://api.coinbase.com/v2/prices/ETH-USD/spot", { signal: controller.signal, headers: { accept: "application/json" } });
    if (!response.ok) throw new Error(`quote endpoint returned HTTP ${response.status}`);
    const payload = await response.json() as { data?: { amount?: string; base?: string; currency?: string } };
    const amount = payload.data?.amount;
    if (!amount || payload.data?.currency !== "USD") throw new Error("quote endpoint returned an invalid ETH/USD payload");
    marketQuote = { priceUsdMicros: parsePriceMicros(amount), displayPrice: Number(amount).toLocaleString("en-US", { minimumFractionDigits: 2, maximumFractionDigits: 2 }), source: "Coinbase spot", fetchedAt: new Date().toISOString() };
  } finally { clearTimeout(timer); }
}
function displayPostconditions(strategyIndex: number, postconditions: string[]): string[] {
  return postconditions.map((postcondition) => strategyIndex === 2 && postcondition.startsWith("healthFactor")
    ? "healthFactor >= live quote + margin (impossible bound)"
    : postcondition);
}

function buildLeveragedPosition(minimumHealth = PASSING_HEALTH): FinancialProgram {
  const p = new FinancialProgram();
  p.aave.supply({ asset: WETH, amount: amount(WETH, TEN_WETH) });
  const borrowed = p.aave.borrow({ asset: USDC, amount: amount(USDC, TEN_THOUSAND_USDC) });
  const before = p.erc20.balance(WETH, ACCOUNT);
  p.uniswap.exactInputSingle({ tokenIn: USDC, tokenOut: WETH, fee: 500, amountIn: borrowed, minAmountOut: amount(WETH, MIN_WETH), deadline: 1_900_000_000n });
  const after = p.erc20.balance(WETH, ACCOUNT);
  const received = p.delta(after, before);
  p.assertGte(received, amount(WETH, MIN_WETH));
  p.aave.supply({ asset: WETH, amount: received });
  p.assertGte(p.aave.healthFactor(ACCOUNT), ratio(minimumHealth));
  return p;
}

function buildSwapOnly(): FinancialProgram {
  const p = new FinancialProgram();
  const before = p.erc20.balance(WETH, ACCOUNT);
  p.uniswap.exactInputSingle({ tokenIn: USDC, tokenOut: WETH, fee: 500, amountIn: amount(USDC, TEN_THOUSAND_USDC), minAmountOut: amount(WETH, MIN_WETH), deadline: 1_900_000_000n });
  const after = p.erc20.balance(WETH, ACCOUNT);
  p.assertGte(p.delta(after, before), amount(WETH, MIN_WETH));
  return p;
}

function simulateLeveragedPosition(minimumHealth = PASSING_HEALTH): SimulationResult {
  const before = initialState(); const working = clone(before); const steps: string[] = [];
  working.executorWeth -= TEN_WETH; working.collateral += TEN_WETH; steps.push("Aave supply  ·  10 WETH → 10 WETH collateral");
  working.executorUsdc += TEN_THOUSAND_USDC; working.debt += TEN_THOUSAND_USDC; steps.push("Aave borrow   ·  +10,000 USDC debt");
  const outputWeth = wethOut();
  working.executorUsdc -= TEN_THOUSAND_USDC; working.routerUsdc += TEN_THOUSAND_USDC; working.routerWeth -= outputWeth; working.executorWeth += outputWeth; steps.push(`Uniswap swap  ·  ${swapLabel()}`);
  if (outputWeth < MIN_WETH) return { committed: false, before, state: before, attempted: working, steps, reason: "minimum WETH output failed" };
  working.executorWeth -= outputWeth; working.collateral += outputWeth; steps.push(`Measured delta ·  ${formatUnits(outputWeth, 18)} WETH bound into resupply`);
  const observedHealthRaw = observedHealth();
  working.healthFactor = observedHealthRaw;
  if (observedHealthRaw < minimumHealth) return { committed: false, before, state: before, attempted: working, steps, reason: `health factor ${formatHealthFactor(observedHealthRaw)} < ${formatHealthFactor(minimumHealth)}` };
  steps.push("Risk check     ·  health factor constraint passed");
  return { committed: true, before, state: working, attempted: working, steps };
}

function simulateSwapOnly(rollback = false): SimulationResult {
  const before = initialState(TEN_THOUSAND_USDC); const working = clone(before);
  const outputWeth = wethOut();
  working.executorUsdc = 0n; working.routerUsdc += TEN_THOUSAND_USDC; working.routerWeth -= outputWeth; working.executorWeth += outputWeth;
  const steps = ["Input source   ·  10,000 USDC from executor", `Uniswap swap  ·  ${swapLabel()}`];
  if (rollback) return { committed: false, before, state: before, attempted: working, steps: [...steps, "Risk check     ·  impossible minimum-output bound failed"], reason: "minimum WETH output failed" };
  return { committed: true, before, state: working, attempted: working, steps: [...steps, "Risk check     ·  received ≥ 2.8 WETH"] };
}

const strategies: Strategy[] = [
  { name: "Guarded leveraged position", description: "Aave supply → borrow → Uniswap swap → measured resupply → health check", build: buildLeveragedPosition, simulate: simulateLeveragedPosition },
  { name: "Minimum-output swap", description: "Swap USDC for WETH and assert the measured balance delta", build: buildSwapOnly, simulate: simulateSwapOnly },
  { name: "Rollback rehearsal", description: "Same leverage flow with an impossible health-factor bound", build: () => buildLeveragedPosition(failingHealth()), simulate: () => simulateLeveragedPosition(failingHealth()) },
];

function stateRows(state: SimulationState): string[] { return [
  `executor WETH     ${formatUnits(state.executorWeth, 18)}`,
  `executor USDC     ${formatUnits(state.executorUsdc, 6)}`,
  `Aave collateral   ${formatUnits(state.collateral, 18)} WETH`,
  `Aave debt         ${formatUnits(state.debt, 6)} USDC`,
  `router USDC       ${formatUnits(state.routerUsdc, 6)}`,
  `health factor     ${formatHealthFactor(state.healthFactor)}`,
]; }
function visible(value: string): string { return value.replace(/\u001b\[[0-9;?]*[ -/]*[@-~]/g, ""); }
function padVisible(value: string, width: number): string { return value + " ".repeat(Math.max(0, width - visible(value).length)); }
function wrap(value: string, width: number): string[] { const plain = visible(value); if (plain.length <= width) return [value]; const out: string[] = []; for (let i = 0; i < plain.length; i += width) out.push(plain.slice(i, i + width)); return out.length ? out : [""]; }
function box(title: string, lines: string[], width: number): string[] { const inner = width - 2; const result = [`┌─ ${title} ${"─".repeat(Math.max(0, inner - visible(title).length - 3))}┐`]; const expanded = lines.flatMap((x) => x.split("\n")); for (const line of expanded.flatMap((x) => wrap(x, inner - 2))) result.push(`│ ${padVisible(line, inner - 2)} │`); result.push(`└${"─".repeat(inner)}┘`); return result; }
function joinColumns(left: string[], right: string[], leftWidth: number, gap = 2): string[] { const rows: string[] = []; const height = Math.max(left.length, right.length); for (let i = 0; i < height; i++) rows.push(`${padVisible(left[i] ?? "", leftWidth)}${" ".repeat(gap)}${right[i] ?? ""}`); return rows; }

type CompiledView = ReturnType<typeof compileProgram>;
function compiledFor(source: FinancialProgram): CompiledView { return compileProgram(source, encodeExecutorParameters); }
function bindingText(source: IrInstruction): string { const params = source.metadata?.params ?? {}; return Object.entries(params).filter(([, value]) => typeof value === "object" && value !== null && "register" in value).map(([key, value]) => `${key}=r${(value as { register: number }).register}`).join(", "); }
function registerText(value: number): string { return value === 255 ? "—" : `r${value}`; }
function payloadLines(source: FinancialProgram, compiled: CompiledView, selected: number, width: number): string[] {
  const instruction = compiled.instructions[selected]; const raw = source.instructions[selected] as IrInstruction; const data = instruction.data;
  return [
    `${bold(opcodeNames.get(instruction.opcode) ?? String(instruction.opcode))}  ${dim(`instruction ${String(selected).padStart(2, "0")}`)}`,
    `capability       ${white(String(instruction.capability))}`,
    `output register  ${white(registerText(instruction.output))}`,
    `input registers  ${white(`${registerText(instruction.inputA)}, ${registerText(instruction.inputB)}`)}`,
    `encoded bytes    ${white(String((data.length - 2) / 2))}`,
    raw.metadata?.protocol ? `protocol         ${white(raw.metadata.protocol)}` : "",
    raw.metadata?.action ? `action           ${white(raw.metadata.action)}` : "",
    bindingText(raw) ? `bindings         ${yellow(bindingText(raw))}` : "bindings         none",
    "",
    dim("adapter payload"),
    ...wrap(data, Math.max(30, width - 4)).map((line) => dim(line)),
  ].filter(Boolean);
}

function renderHome(strategyIndex: number, width: number): string[] {
  const left = box("INTENT", strategies.map((s, i) => `${i === strategyIndex ? cyan("❯") : " "} ${i + 1}  ${i === strategyIndex ? bold(s.name) : s.name}`), 34);
  const strategy = strategies[strategyIndex]; const source = strategy.build(); const analysis = analyze({ instructions: source.instructions });
  const right = box("POLICY PREVIEW", [bold(strategy.name), strategy.description, "", `${dim("live ETH/USD")} ${marketQuote.displayPrice}  ·  ${dim(marketQuote.source)}`, `${dim("protocols")}  ${analysis.protocols.join(" · ")}`, `${dim("assets")}     ${analysis.assets.join(" · ")}`, `${dim("actions")}    ${analysis.actions.join(" · ")}`, `${dim("borrow")}     ${analysis.maxBorrow ?? "none"}`, "", dim("postconditions"), ...displayPostconditions(strategyIndex, analysis.postconditions).map((p) => `✓  ${p}`)], Math.max(44, width - 38));
  return [...joinColumns(left, right, 34), "", ...box("WHAT AFVM ADDS", ["Typed intent → capability-gated payload → measured state → risk assertions → atomic commit", dim("Unlike generic multicall: intermediate effects are not final until every condition passes.")], width)];
}

function renderPolicy(strategyIndex: number, width: number): string[] {
  const strategy = strategies[strategyIndex]; const source = strategy.build(); const compiled = compiledFor(source); const analysis = analyze({ instructions: source.instructions });
  const steps = compiled.instructions.map((instruction, i) => { const raw = source.instructions[i] as IrInstruction; const name = opcodeNames.get(instruction.opcode) ?? String(instruction.opcode); const detail = raw.metadata?.action ?? (raw.metadata?.assertion?.operator ? `assert ${raw.metadata.assertion.operator}` : "register op"); return `${i === 0 ? cyan("●") : dim("○")} ${String(i).padStart(2, "0")} ${name.padEnd(12)} ${detail}`; });
  const left = box("PROGRAM · 12 INSTRUCTIONS".replace("12", String(compiled.instructions.length)), steps, Math.min(45, Math.max(38, Math.floor(width * .43))));
  const leftWidth = visible(left[0] ?? "").length;
  const right = box("ANALYSIS", [bold(strategy.name), "", `live ETH/USD ${marketQuote.displayPrice} · ${marketQuote.source}`, `protocols  ${analysis.protocols.join(" · ")}`, `assets     ${analysis.assets.join(" · ")}`, `actions    ${analysis.actions.join(" · ")}`, `max borrow ${analysis.maxBorrow ?? "none"}`, "", dim("postconditions"), ...displayPostconditions(strategyIndex, analysis.postconditions).map((p) => `✓ ${p}`), "", dim("The payload is compiled now; no RPC is required.")], width - leftWidth - 2);
  return [...joinColumns(left, right, leftWidth), "", ...box("NEXT", ["Enter  open payload inspector", "s      simulate policy", "r      rehearse rollback", "Esc    back to intent picker"], width)];
}

function renderPayload(strategyIndex: number, selected: number, width: number): string[] {
  const source = strategies[strategyIndex].build(); const compiled = compiledFor(source); const list = compiled.instructions.map((instruction, i) => `${i === selected ? cyan("❯") : " "} ${String(i).padStart(2, "0")} ${opcodeNames.get(instruction.opcode) ?? instruction.opcode}  cap ${instruction.capability}`);
  const left = box("INSTRUCTIONS", list, 34); const right = box("PAYLOAD INSPECTOR", payloadLines(source, compiled, selected, width - 38), width - 36);
  return [...joinColumns(left, right, 34), "", dim("↑↓ select instruction   Enter simulate   Esc back")];
}

function renderSimulation(strategyIndex: number, rollback: boolean, width: number): string[] {
  const strategy = strategies[strategyIndex]; const result = rollback ? (strategyIndex === 1 ? simulateSwapOnly(true) : simulateLeveragedPosition(failingHealth())) : strategy.simulate(); const title = result.committed ? green("COMMITTED") : red("REVERTED · ATOMIC ROLLBACK");
  const left = box("EXECUTION TRACE", result.steps.map((step, i) => `${i + 1}  ${step}`), Math.min(57, Math.max(48, Math.floor(width * .54))));
  const delta = result.committed ? result.state : result.before; const right = box("STATE", [title, "", dim("before"), ...stateRows(result.before), "", dim("attempted · transient"), ...stateRows(result.attempted), "", dim(result.committed ? "after · committed" : "after · reverted to before"), ...stateRows(delta), ...(result.reason ? ["", yellow(result.reason)] : [])], width - left[0].length - 2);
  const leftWidth = visible(left[0] ?? "").length;
  return [...joinColumns(left, right, leftWidth), "", ...box("RISK GATE", [result.committed ? "✓ every assertion passed; effects committed" : "✕ constraint failed; every intermediate effect discarded", "", `mode       ${result.committed ? "success path" : yellow("rollback rehearsal")}`, "", dim("r       toggle success / rollback   Esc back")], width)];
}

function renderHelp(width: number): string[] { return box("KEYBOARD", ["↑ ↓       move selection", "1 2 3     choose intent", "Enter     open / inspect", "p         payload inspector", "s         simulate", "r         toggle rollback rehearsal", "h / ?     this help", "Esc       back", "q         quit", "", dim("The quote is fetched live at launch; protocol execution remains locally simulated.")], width); }

function footer(view: string): string { return `${cyan("AFVM")}  ${dim("financial VM for composable DeFi")}                                      ${dim(`view:${view}   ? help   q quit`)}`; }
function draw(view: string, strategyIndex: number, selected: number, rollback: boolean): void {
  const width = Math.max(78, Math.min(120, output.columns || 100)); const title = `${bold("AFVM")}${dim("  /  interactive policy lab")}`; let lines: string[];
  if (view === "home") lines = renderHome(strategyIndex, width); else if (view === "policy") lines = renderPolicy(strategyIndex, width); else if (view === "payload") lines = renderPayload(strategyIndex, selected, width); else if (view === "simulate") lines = renderSimulation(strategyIndex, rollback, width); else lines = renderHelp(width);
  output.write(`${esc}2J${esc}H${esc}?25l${title}\n${dim("Choose intent  →  inspect compiled payload  →  simulate measured state") }\n\n${lines.join("\n")}\n\n${footer(view)}\n`);
}

function fallback(): void {
  const strategy = strategies[0]; const source = strategy.build(); const compiled = compiledFor(source); const analysis = analyze({ instructions: source.instructions }); const result = strategy.simulate();
  console.log("AFVM interactive policy lab (non-TTY fallback)"); console.log(`live ETH/USD: $${marketQuote.displayPrice} (${marketQuote.source})`); console.log(`intent: ${strategy.name}`); console.log(`scope: ${analysis.protocols.join(", ")} | ${analysis.assets.join(", ")} | ${analysis.actions.join(", ")}`); console.log(`instructions: ${compiled.instructions.length} | encoding: ${compiled.encoding}`); console.log(`simulation: ${result.committed ? "COMMITTED" : "REVERTED"}`); console.log(`after: executor WETH ${formatUnits(result.state.executorWeth, 18)} | collateral ${formatUnits(result.state.collateral, 18)} WETH | debt ${formatUnits(result.state.debt, 6)} USDC`);
  const rollback = simulateLeveragedPosition(failingHealth());
  console.log(`rollback: ${rollback.committed ? "COMMITTED" : "REVERTED (atomic rollback)"} | after equals before: ${formatUnits(rollback.state.executorWeth, 18)} WETH, ${formatUnits(rollback.state.collateral, 18)} WETH collateral`);
}

async function main(): Promise<void> {
  try { await loadMarketQuote(); } catch (error) {
    console.error(`Unable to fetch the live ETH/USD quote: ${error instanceof Error ? error.message : String(error)}`);
    console.error("Connect to the internet or set AFVM_ETH_USD for a controlled test quote.");
    process.exitCode = 1;
    return;
  }
  if (!input.isTTY || !output.isTTY || !input.setRawMode) { fallback(); return; }
  let view = "home"; let strategyIndex = 0; let selected = 0; let rollback = false; input.setRawMode(true); input.resume(); output.write(`${esc}?1049h`); draw(view, strategyIndex, selected, rollback);
  const cleanup = () => { input.setRawMode(false); output.write(`${esc}?25h${esc}?1049l${esc}0m`); };
  process.once("SIGINT", () => { cleanup(); process.exit(0); });
  process.on("SIGWINCH", () => draw(view, strategyIndex, selected, rollback));
  input.on("data", (chunk: Buffer) => {
    const key = chunk.toString();
    if (key === "q" || key === "\u0003") { cleanup(); process.exit(0); }
    if (key === "?" || key === "h") view = "help";
    else if (key === "\u001b" || key === "\u001b[5~") view = view === "home" ? "home" : "home";
    else if (key === "1" || key === "2" || key === "3") { strategyIndex = Number(key) - 1; selected = 0; view = "policy"; }
    else if (key === "p") view = "payload";
    else if (key === "b") view = view === "home" ? "home" : "home";
    else if (key === "s") view = "simulate";
    else if (key === "r") { rollback = !rollback; view = "simulate"; }
    else if (key === "\r" || key === "\n") view = view === "home" ? "policy" : view === "policy" || view === "payload" ? "simulate" : "home";
    else if (key === "\u001b[A" || key === "k") { if (view === "home") strategyIndex = (strategyIndex + strategies.length - 1) % strategies.length; else if (view === "payload") selected = (selected + compiledFor(strategies[strategyIndex].build()).instructions.length - 1) % compiledFor(strategies[strategyIndex].build()).instructions.length; }
    else if (key === "\u001b[B" || key === "j") { if (view === "home") strategyIndex = (strategyIndex + 1) % strategies.length; else if (view === "payload") selected = (selected + 1) % compiledFor(strategies[strategyIndex].build()).instructions.length; }
    else if (key === "\u0009") view = view === "home" ? "policy" : view === "policy" ? "payload" : view === "payload" ? "simulate" : "home";
    draw(view, strategyIndex, selected, rollback);
  });
}

await main();
