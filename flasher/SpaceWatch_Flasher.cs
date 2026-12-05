using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.IO.Ports;
using System.Management;
using System.Reflection;
using System.Text.RegularExpressions;

namespace SpaceWatchFlasher
{
    internal class PortEntry
    {
        public string PortName;
        public string Description;
        public bool IsLikelyEsp32;
    }

    internal static class Program
    {
        private static readonly string[] RequiredBins = {
            "bootloader.bin",
            "partitions.bin",
            "boot_app0.bin",
            "spacewatch.bin"
        };

        private static int Main(string[] args)
        {
            Console.Title = "SpaceWatch Flasher v1.0.0 - LilyGO T-Display-S3";
            PrintBanner();

            bool selfTest = false;
            string cliPort = null;
            for (int i = 0; i < args.Length; i++)
            {
                if (string.Equals(args[i], "--self-test", StringComparison.OrdinalIgnoreCase))
                {
                    selfTest = true;
                }
                else if (string.Equals(args[i], "--port", StringComparison.OrdinalIgnoreCase) && i + 1 < args.Length)
                {
                    cliPort = args[++i].Trim();
                }
            }

            string tempDir = null;
            try
            {
                string workDir = PrepareWorkingFiles(out tempDir);
                if (workDir == null)
                {
                    PauseIfInteractive(selfTest);
                    return 1;
                }

                List<PortEntry> ports = DetectComPorts();
                if (selfTest)
                {
                    Console.WriteLine("[SELF-TEST] File verificati in: " + workDir);
                    foreach (string name in RequiredBins)
                    {
                        FileInfo fi = new FileInfo(Path.Combine(workDir, name));
                        Console.WriteLine(string.Format("  - {0,-16} : {1,9} byte", name, fi.Length));
                    }
                    FileInfo espInfo = new FileInfo(Path.Combine(workDir, "esptool.exe"));
                    Console.WriteLine(string.Format("  - {0,-16} : {1,9} byte", "esptool.exe", espInfo.Length));
                    Console.WriteLine("[SELF-TEST] Porte COM rilevate: " + ports.Count);
                    foreach (PortEntry p in ports)
                    {
                        Console.WriteLine(string.Format("  - {0}: {1}{2}", p.PortName, p.Description, p.IsLikelyEsp32 ? " [ESP32/CH9102]" : ""));
                    }
                    Console.WriteLine("[SELF-TEST] OK");
                    return 0;
                }

                string selectedPort = SelectPort(ports, cliPort);
                if (string.IsNullOrEmpty(selectedPort))
                {
                    Console.WriteLine("\nOperazione annullata dall'utente.");
                    PauseIfInteractive(false);
                    return 1;
                }

                Console.Write("\nVuoi cancellare prima tutta la flash (Erase Flash: cancella sfondi e impostazioni NVS)? [s/N]: ");
                string eraseAns = (Console.ReadLine() ?? "").Trim();
                bool eraseAll = eraseAns.Equals("s", StringComparison.OrdinalIgnoreCase) ||
                                eraseAns.Equals("y", StringComparison.OrdinalIgnoreCase);

                Console.WriteLine("\nPronto al flashing su " + selectedPort + ":");
                Console.WriteLine("  - Bootloader (0x0000) : bootloader.bin");
                Console.WriteLine("  - Partitions (0x8000) : partitions.bin");
                Console.WriteLine("  - Boot App0  (0xe000) : boot_app0.bin");
                Console.WriteLine("  - Firmware   (0x10000): spacewatch.bin");
                if (eraseAll) Console.WriteLine("  - Erase Flash         : ATTIVO");

                Console.Write("\nPremi INVIO per avviare il flashing (oppure N + INVIO per annullare): ");
                string confirm = (Console.ReadLine() ?? "").Trim();
                if (confirm.Equals("n", StringComparison.OrdinalIgnoreCase))
                {
                    Console.WriteLine("Flashing annullato.");
                    PauseIfInteractive(false);
                    return 0;
                }

                string esptoolPath = Path.Combine(workDir, "esptool.exe");
                if (eraseAll)
                {
                    Console.WriteLine("\n[1/2] Cancellazione flash completa...");
                    int eraseCode = RunEsptool(esptoolPath, string.Format("--chip esp32s3 --port \"{0}\" --baud 460800 erase_flash", selectedPort));
                    if (eraseCode != 0)
                    {
                        Console.ForegroundColor = ConsoleColor.Red;
                        Console.WriteLine("\nErrore durante erase_flash (codice " + eraseCode + ").");
                        Console.ResetColor();
                        PrintBootHint();
                        PauseIfInteractive(false);
                        return eraseCode;
                    }
                }

                Console.WriteLine("\n[Flashing SpaceWatch a 921600 baud...]");
                int code = FlashAtBaud(esptoolPath, workDir, selectedPort, 921600);
                if (code != 0)
                {
                    Console.ForegroundColor = ConsoleColor.Yellow;
                    Console.WriteLine("\nTentativo a 921600 baud non riuscito (codice " + code + ").");
                    Console.ResetColor();
                    Console.Write("Vuoi riprovare a velocita' ridotta (460800 baud)? [S/n]: ");
                    string retry = (Console.ReadLine() ?? "").Trim();
                    if (!retry.Equals("n", StringComparison.OrdinalIgnoreCase))
                    {
                        code = FlashAtBaud(esptoolPath, workDir, selectedPort, 460800);
                    }
                }

                if (code == 0)
                {
                    Console.ForegroundColor = ConsoleColor.Green;
                    Console.WriteLine("\n========================================================");
                    Console.WriteLine("  FLASH COMPLETATO CON SUCCESSO! SpaceWatch si sta riavviando.");
                    Console.WriteLine("========================================================");
                    Console.ResetColor();
                }
                else
                {
                    Console.ForegroundColor = ConsoleColor.Red;
                    Console.WriteLine("\nFlashing fallito con codice " + code + ".");
                    Console.ResetColor();
                    PrintBootHint();
                }

                PauseIfInteractive(false);
                return code;
            }
            catch (Exception ex)
            {
                Console.ForegroundColor = ConsoleColor.Red;
                Console.WriteLine("\nErrore imprevisto: " + ex.Message);
                Console.ResetColor();
                PauseIfInteractive(selfTest);
                return 1;
            }
            finally
            {
                if (tempDir != null && Directory.Exists(tempDir))
                {
                    try { Directory.Delete(tempDir, true); } catch { }
                }
            }
        }

        private static void PrintBanner()
        {
            Console.ForegroundColor = ConsoleColor.Cyan;
            Console.WriteLine("========================================================");
            Console.WriteLine("        SPACEWATCH FLASHER v1.0.0 (LilyGO T-Display-S3) ");
            Console.WriteLine("========================================================");
            Console.ResetColor();
        }

        private static void PrintBootHint()
        {
            Console.WriteLine("\nSuggerimenti se la scheda non risponde:");
            Console.WriteLine(" 1. Verifica che il cavo USB supporti i dati (non solo ricarica).");
            Console.WriteLine(" 2. Tieni premuto il tasto BOOT (GPIO 0), premi e rilascia RESET, poi rilascia BOOT.");
            Console.WriteLine(" 3. Chiudi Arduino IDE / PlatformIO / Serial Monitor eventualmente aperti sulla porta.");
        }

        private static string PrepareWorkingFiles(out string tempDir)
        {
            tempDir = null;
            string exeDir = AppDomain.CurrentDomain.BaseDirectory;
            string localBinDir = Path.Combine(exeDir, "bin");

            if (HasAllFiles(localBinDir))
            {
                return localBinDir;
            }

            // Fallback standalone: estrae i binari ed esptool.exe dalle risorse incorporate nell'eseguibile
            Assembly asm = Assembly.GetExecutingAssembly();
            string[] resNames = asm.GetManifestResourceNames();
            if (resNames.Length == 0)
            {
                Console.ForegroundColor = ConsoleColor.Red;
                Console.WriteLine("Cartella 'bin' non trovata accanto all'eseguibile e nessuna risorsa incorporata.");
                Console.ResetColor();
                return null;
            }

            string extractDir = Path.Combine(Path.GetTempPath(), "SpaceWatch_Flasher_" + Guid.NewGuid().ToString("N").Substring(0, 8));
            Directory.CreateDirectory(extractDir);
            tempDir = extractDir;

            List<string> needed = new List<string>(RequiredBins) { "esptool.exe" };
            foreach (string fileName in needed)
            {
                string match = null;
                foreach (string r in resNames)
                {
                    if (r.Equals(fileName, StringComparison.OrdinalIgnoreCase) ||
                        r.EndsWith("." + fileName, StringComparison.OrdinalIgnoreCase))
                    {
                        match = r;
                        break;
                    }
                }
                if (match == null)
                {
                    Console.ForegroundColor = ConsoleColor.Red;
                    Console.WriteLine("Risorsa mancante nell'eseguibile: " + fileName);
                    Console.ResetColor();
                    return null;
                }
                using (Stream s = asm.GetManifestResourceStream(match))
                using (FileStream fs = File.Create(Path.Combine(extractDir, fileName)))
                {
                    s.CopyTo(fs);
                }
            }

            return extractDir;
        }

        private static bool HasAllFiles(string dir)
        {
            if (!Directory.Exists(dir)) return false;
            if (!File.Exists(Path.Combine(dir, "esptool.exe"))) return false;
            foreach (string b in RequiredBins)
            {
                if (!File.Exists(Path.Combine(dir, b))) return false;
            }
            return true;
        }

        private static List<PortEntry> DetectComPorts()
        {
            Dictionary<string, string> descriptions = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
            try
            {
                using (ManagementObjectSearcher searcher = new ManagementObjectSearcher(
                    "SELECT Name, Description FROM Win32_PnPEntity WHERE Name LIKE '%(COM%'"))
                {
                    foreach (ManagementObject obj in searcher.Get())
                    {
                        string name = obj["Name"] != null ? obj["Name"].ToString() : "";
                        Match m = Regex.Match(name, @"\((COM\d+)\)", RegexOptions.IgnoreCase);
                        if (m.Success)
                        {
                            string port = m.Groups[1].Value.ToUpperInvariant();
                            descriptions[port] = name;
                        }
                    }
                }
            }
            catch
            {
                // Fallback silenzioso su SerialPort.GetPortNames()
            }

            string[] rawPorts = SerialPort.GetPortNames();
            HashSet<string> seen = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
            List<PortEntry> result = new List<PortEntry>();

            foreach (string p in rawPorts)
            {
                string port = p.Trim().ToUpperInvariant();
                if (!seen.Add(port)) continue;
                string desc = descriptions.ContainsKey(port) ? descriptions[port] : "Porta seriale";
                string lower = desc.ToLowerInvariant();
                bool likely = lower.Contains("ch9102") ||
                              lower.Contains("ch340") ||
                              lower.Contains("usb-enhanced-serial") ||
                              lower.Contains("cp210") ||
                              lower.Contains("esp32") ||
                              lower.Contains("jtag") ||
                              lower.Contains("dispositivo seriale usb") ||
                              lower.Contains("usb serial device");
                result.Add(new PortEntry { PortName = port, Description = desc, IsLikelyEsp32 = likely });
            }

            result.Sort((a, b) => string.Compare(a.PortName, b.PortName, StringComparison.OrdinalIgnoreCase));
            return result;
        }

        private static string SelectPort(List<PortEntry> ports, string cliPort)
        {
            if (!string.IsNullOrEmpty(cliPort))
            {
                return cliPort.ToUpperInvariant();
            }

            Console.WriteLine("\nPorte COM rilevate:");
            if (ports.Count == 0)
            {
                Console.ForegroundColor = ConsoleColor.Yellow;
                Console.WriteLine("  Nessuna porta COM rilevata al momento.");
                Console.ResetColor();
                Console.Write("Collega SpaceWatch via USB e digita il nome porta (es. COM5) oppure INVIO per uscire: ");
                string manual = (Console.ReadLine() ?? "").Trim();
                return manual.Length > 0 ? manual.ToUpperInvariant() : null;
            }

            List<PortEntry> likelyPorts = new List<PortEntry>();
            for (int i = 0; i < ports.Count; i++)
            {
                PortEntry p = ports[i];
                if (p.IsLikelyEsp32) likelyPorts.Add(p);
                string tag = p.IsLikelyEsp32 ? "  <-- [CONSIGLIATA ESP32-S3]" : "";
                Console.WriteLine(string.Format("  [{0}] {1,-6} - {2}{3}", i + 1, p.PortName, p.Description, tag));
            }

            string defaultPort = likelyPorts.Count == 1
                ? likelyPorts[0].PortName
                : (ports.Count == 1 ? ports[0].PortName : "");

            if (!string.IsNullOrEmpty(defaultPort))
            {
                Console.Write("\nPremi INVIO per usare " + defaultPort + ", oppure digita numero / nome porta (es. COM5): ");
            }
            else
            {
                Console.Write("\nInserisci il numero [1.." + ports.Count + "] o il nome porta (es. COM5): ");
            }

            string input = (Console.ReadLine() ?? "").Trim();
            if (string.IsNullOrEmpty(input))
            {
                return string.IsNullOrEmpty(defaultPort) ? null : defaultPort;
            }

            int idx;
            if (int.TryParse(input, out idx) && idx >= 1 && idx <= ports.Count)
            {
                return ports[idx - 1].PortName;
            }

            if (Regex.IsMatch(input, @"^\d+$"))
            {
                return "COM" + input;
            }

            return input.ToUpperInvariant();
        }

        private static int FlashAtBaud(string esptoolPath, string binDir, string port, int baud)
        {
            string args = string.Format(
                "--chip esp32s3 --port \"{0}\" --baud {1} --before default_reset --after hard_reset " +
                "write_flash -z --flash_mode dio --flash_freq 80m --flash_size 16MB " +
                "0x0 \"{2}\" 0x8000 \"{3}\" 0xe000 \"{4}\" 0x10000 \"{5}\"",
                port,
                baud,
                Path.Combine(binDir, "bootloader.bin"),
                Path.Combine(binDir, "partitions.bin"),
                Path.Combine(binDir, "boot_app0.bin"),
                Path.Combine(binDir, "spacewatch.bin")
            );
            return RunEsptool(esptoolPath, args);
        }

        private static int RunEsptool(string esptoolPath, string arguments)
        {
            ProcessStartInfo psi = new ProcessStartInfo
            {
                FileName = esptoolPath,
                Arguments = arguments,
                UseShellExecute = false,
                CreateNoWindow = false
            };
            using (Process proc = Process.Start(psi))
            {
                proc.WaitForExit();
                return proc.ExitCode;
            }
        }

        private static void PauseIfInteractive(bool selfTest)
        {
            if (selfTest) return;
            Console.WriteLine("\nPremi un tasto per chiudere...");
            try { Console.ReadKey(true); } catch { }
        }
    }
}

