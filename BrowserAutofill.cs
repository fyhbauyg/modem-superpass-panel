using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Net;
using System.Net.Sockets;
using System.Net.WebSockets;
using System.Text;
using System.Threading;
using System.Web.Script.Serialization;

static class Program
{
    const string AccountEnv = "MODEM_AUTOFILL_ACCOUNT";
    const string PasswordEnv = "MODEM_AUTOFILL_PASSWORD";

    static int Main(string[] args)
    {
        string url = null;
        for (int i = 0; i < args.Length; i++)
        {
            if (args[i] == "--url" && i + 1 < args.Length) url = args[++i];
        }
        if (String.IsNullOrEmpty(url))
        {
            Console.Error.WriteLine("usage: modem-autofill.exe --url <login-page-url>");
            return 2;
        }

        string account = Environment.GetEnvironmentVariable(AccountEnv);
        string password = Environment.GetEnvironmentVariable(PasswordEnv);
        // Do not let the browser process inherit credentials through its environment.
        Environment.SetEnvironmentVariable(AccountEnv, null);
        Environment.SetEnvironmentVariable(PasswordEnv, null);
        if (String.IsNullOrEmpty(account) || String.IsNullOrEmpty(password))
        {
            Console.Error.WriteLine("missing credentials in environment");
            return 2;
        }

        string browser = FindBrowser();
        if (browser == null)
        {
            Console.Error.WriteLine("browser not found: Microsoft Edge or Google Chrome is required");
            return 3;
        }

        string profileBase = Path.Combine(
            Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData),
            "ModemSuperPassPanel", "browser-profiles");
        CleanupOldProfiles(profileBase);
        string profileDir = Path.Combine(profileBase,
            "profile-" + DateTime.Now.ToString("yyyyMMdd-HHmmss") + "-" + Guid.NewGuid().ToString("N").Substring(0, 6));
        Directory.CreateDirectory(profileDir);

        int port = GetFreeTcpPort();
        Process browserProcess = null;
        ClientWebSocket ws = null;
        try
        {
            ProcessStartInfo psi = new ProcessStartInfo();
            psi.FileName = browser;
            psi.Arguments =
                "--remote-debugging-port=" + port +
                " --user-data-dir=\"" + profileDir + "\"" +
                " --no-first-run --no-default-browser-check --disable-sync" +
                " --disable-features=Translate,msEdgeTranslate,msEdgeFirstRunExperience,msEdgeCopilot,msEdgeSidebarV2" +
                " --remote-allow-origins=* --new-window about:blank";
            // Detach from the helper's stdin/stdout/stderr pipes. If the browser
            // inherited them, the panel would block in ReadToEnd after the helper exits.
            psi.UseShellExecute = true;
            psi.CreateNoWindow = false;
            psi.WindowStyle = ProcessWindowStyle.Normal;
            browserProcess = Process.Start(psi);

            string wsUrl = WaitForPageTarget(port, 30000);
            ws = new ClientWebSocket();
            var connect = ws.ConnectAsync(new Uri(wsUrl), CancellationToken.None);
            if (!connect.Wait(15000)) throw new TimeoutException("DevTools WebSocket connect timeout");

            JavaScriptSerializer json = new JavaScriptSerializer();
            int nextId = 0;

            Invoke(ws, json, ref nextId, "Page.enable", null);
            Invoke(ws, json, ref nextId, "Runtime.enable", null);

            Dictionary<string, object> navigation = new Dictionary<string, object>();
            navigation["url"] = url;
            Invoke(ws, json, ref nextId, "Page.navigate", navigation);

            string readyScript =
                "(function(){" +
                "var u=document.querySelector('#user_name, input[name=\"user_name\"]');" +
                "var p=document.querySelector('#password, input[name=\"password\"]');" +
                "if(location.href.indexOf('/html/login_CM.html')<0)return 'nav';" +
                "if(document.readyState!=='complete')return 'loading';" +
                "if(!u||!p)return 'missing';" +
                "return 'ready';" +
                "})()";

            bool ready = false;
            DateTime deadline = DateTime.UtcNow.AddSeconds(30);
            while (DateTime.UtcNow < deadline)
            {
                try
                {
                    object v = Eval(ws, json, ref nextId, readyScript);
                    string s = v == null ? "" : Convert.ToString(v);
                    if (s == "ready") { ready = true; break; }
                    if (s == "missing" && DateTime.UtcNow > deadline.AddSeconds(-20))
                        throw new Exception("login page loaded but user_name/password fields were not found");
                }
                catch (Exception)
                {
                    // The execution context can briefly disappear during navigation; retry until deadline.
                }
                Thread.Sleep(300);
            }
            if (!ready) throw new TimeoutException("login page did not expose user_name/password fields in time");

            // Let jQuery's document.ready handler (which clears the fields) finish first.
            Thread.Sleep(800);

            string userJson = json.Serialize(account);
            string passJson = json.Serialize(password);
            string fillScript =
                "(function(){" +
                "var u=document.querySelector('#user_name, input[name=\"user_name\"]');" +
                "var p=document.querySelector('#password, input[name=\"password\"]');" +
                "if(!u||!p)return 'missing';" +
                "u.focus();u.value=" + userJson + ";" +
                "p.value=" + passJson + ";" +
                "try{u.dispatchEvent(new Event('input',{bubbles:true}));p.dispatchEvent(new Event('input',{bubbles:true}));" +
                "u.dispatchEvent(new Event('change',{bubbles:true}));p.dispatchEvent(new Event('change',{bubbles:true}));}catch(e){}" +
                "p.focus();" +
                "return (u.value===" + userJson + " && p.value===" + passJson + ") ? 'ok' : 'mismatch';" +
                "})()";

            bool filled = false;
            for (int attempt = 0; attempt < 2 && !filled; attempt++)
            {
                object v = Eval(ws, json, ref nextId, fillScript);
                string s = v == null ? "" : Convert.ToString(v);
                if (s == "ok") { filled = true; break; }
                Thread.Sleep(600);
            }
            if (!filled) throw new Exception("failed to fill user_name/password: " + "value mismatch");

            Console.WriteLine("FILLED url=" + url + " browser=" + Path.GetFileName(browser));
            return 0;
        }
        catch (Exception ex)
        {
            Console.Error.WriteLine(ex.Message);
            return 1;
        }
        finally
        {
            if (ws != null)
            {
                try { ws.Dispose(); } catch { }
            }
            // Leave the successfully opened browser window in place for the user.
            // On failure, keep the browser open as well so the page is still usable.
            GC.KeepAlive(browserProcess);
        }
    }

    static string FindBrowser()
    {
        string local = Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData);
        string[] candidates = new string[]
        {
            @"C:\Program Files (x86)\Microsoft\Edge\Application\msedge.exe",
            @"C:\Program Files\Microsoft\Edge\Application\msedge.exe",
            Path.Combine(local, @"Microsoft\Edge\Application\msedge.exe"),
            @"C:\Program Files\Google\Chrome\Application\chrome.exe",
            @"C:\Program Files (x86)\Google\Chrome\Application\chrome.exe",
            Path.Combine(local, @"Google\Chrome\Application\chrome.exe")
        };
        foreach (string p in candidates)
        {
            if (File.Exists(p)) return p;
        }
        return null;
    }

    static void CleanupOldProfiles(string baseDir)
    {
        try
        {
            if (!Directory.Exists(baseDir)) return;
            DateTime cutoff = DateTime.Now.AddDays(-1);
            foreach (string d in Directory.GetDirectories(baseDir))
            {
                try
                {
                    if (Directory.GetLastWriteTime(d) < cutoff) Directory.Delete(d, true);
                }
                catch { }
            }
        }
        catch { }
    }

    static int GetFreeTcpPort()
    {
        TcpListener listener = new TcpListener(IPAddress.Loopback, 0);
        listener.Start();
        try
        {
            return ((IPEndPoint)listener.LocalEndpoint).Port;
        }
        finally
        {
            listener.Stop();
        }
    }

    static string HttpGetLocal(string url)
    {
        HttpWebRequest req = (HttpWebRequest)WebRequest.Create(url);
        req.Proxy = null;
        req.Timeout = 2000;
        req.ReadWriteTimeout = 2000;
        using (HttpWebResponse resp = (HttpWebResponse)req.GetResponse())
        using (Stream stream = resp.GetResponseStream())
        using (StreamReader reader = new StreamReader(stream, Encoding.UTF8))
        {
            return reader.ReadToEnd();
        }
    }

    static string WaitForPageTarget(int port, int timeoutMs)
    {
        JavaScriptSerializer json = new JavaScriptSerializer();
        DateTime deadline = DateTime.UtcNow.AddMilliseconds(timeoutMs);
        Exception last = null;
        while (DateTime.UtcNow < deadline)
        {
            try
            {
                string text = HttpGetLocal("http://127.0.0.1:" + port + "/json/list");
                object parsed = json.DeserializeObject(text);
                object[] list = parsed as object[];
                if (list != null)
                {
                    foreach (object item in list)
                    {
                        Dictionary<string, object> t = item as Dictionary<string, object>;
                        if (t == null) continue;
                        object type;
                        if (t.TryGetValue("type", out type) && Convert.ToString(type) == "page")
                        {
                            object wsObj;
                            if (t.TryGetValue("webSocketDebuggerUrl", out wsObj))
                            {
                                string wsUrl = Convert.ToString(wsObj);
                                if (!String.IsNullOrEmpty(wsUrl)) return wsUrl;
                            }
                        }
                    }
                }
            }
            catch (Exception ex) { last = ex; }
            Thread.Sleep(300);
        }
        throw new TimeoutException("browser DevTools endpoint did not become ready" + (last == null ? "" : ": " + last.Message));
    }

    static void SendText(ClientWebSocket ws, string text)
    {
        byte[] bytes = Encoding.UTF8.GetBytes(text);
        var send = ws.SendAsync(new ArraySegment<byte>(bytes), WebSocketMessageType.Text, true, CancellationToken.None);
        if (!send.Wait(10000)) throw new TimeoutException("DevTools send timeout");
    }

    static string ReceiveText(ClientWebSocket ws)
    {
        byte[] buffer = new byte[8192];
        MemoryStream ms = new MemoryStream();
        while (true)
        {
            var recv = ws.ReceiveAsync(new ArraySegment<byte>(buffer), CancellationToken.None);
            if (!recv.Wait(15000)) throw new TimeoutException("DevTools receive timeout");
            WebSocketReceiveResult r = recv.Result;
            if (r.MessageType == WebSocketMessageType.Close) return null;
            ms.Write(buffer, 0, r.Count);
            if (r.EndOfMessage) break;
        }
        return Encoding.UTF8.GetString(ms.ToArray());
    }

    static Dictionary<string, object> Invoke(ClientWebSocket ws, JavaScriptSerializer json, ref int nextId, string method, object parameters)
    {
        int id = ++nextId;
        Dictionary<string, object> request = new Dictionary<string, object>();
        request["id"] = id;
        request["method"] = method;
        if (parameters != null) request["params"] = parameters;
        SendText(ws, json.Serialize(request));

        while (true)
        {
            string text = ReceiveText(ws);
            if (text == null) throw new Exception("DevTools WebSocket closed");
            Dictionary<string, object> msg = json.DeserializeObject(text) as Dictionary<string, object>;
            if (msg == null) continue;
            object idObj;
            if (!msg.TryGetValue("id", out idObj)) continue; // event
            if (Convert.ToInt32(idObj) != id) continue;
            object errObj;
            if (msg.TryGetValue("error", out errObj) && errObj != null)
            {
                Dictionary<string, object> err = errObj as Dictionary<string, object>;
                string detail = err != null && err.ContainsKey("message") ? Convert.ToString(err["message"]) : Convert.ToString(errObj);
                throw new Exception("DevTools error for " + method + ": " + detail);
            }
            return msg;
        }
    }

    static object Eval(ClientWebSocket ws, JavaScriptSerializer json, ref int nextId, string expression)
    {
        Dictionary<string, object> parameters = new Dictionary<string, object>();
        parameters["expression"] = expression;
        parameters["returnByValue"] = true;
        parameters["awaitPromise"] = false;
        Dictionary<string, object> response = Invoke(ws, json, ref nextId, "Runtime.evaluate", parameters);

        object resultObj;
        if (!response.TryGetValue("result", out resultObj)) return null;
        Dictionary<string, object> result = resultObj as Dictionary<string, object>;
        if (result == null) return null;
        if (result.ContainsKey("exceptionDetails"))
        {
            throw new Exception("JavaScript exception: " + Convert.ToString(result["exceptionDetails"]));
        }
        object remoteObj;
        if (!result.TryGetValue("result", out remoteObj)) return null;
        Dictionary<string, object> remote = remoteObj as Dictionary<string, object>;
        if (remote == null || !remote.ContainsKey("value")) return null;
        return remote["value"];
    }
}
