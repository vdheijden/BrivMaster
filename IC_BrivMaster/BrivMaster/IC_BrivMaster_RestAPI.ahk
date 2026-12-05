; Lightweight non-blocking HTTP REST API server using Winsock2 (ws2_32.dll) + WSAAsyncSelect

class IC_BrivMaster_RestAPI_Class
{
	__New(homeInstance, port := 8123, host := "127.0.0.1")
	{
		this.Home := homeInstance
		this.Port := port
		this.Host := host
		this.ListenSocket := -1
		this.WM_SOCKET := 0x8123
		this.Running := false
		this.SocketHandler := ObjBindMethod(this, "OnSocketEvent")
	}

	Start()
	{
		if (this.Running)
			return true

		VarSetCapacity(wsaData, 408, 0)
		if (DllCall("ws2_32\WSAStartup", "UShort", 0x0202, "Ptr", &wsaData, "Int") != 0)
			return false

		sock := DllCall("ws2_32\socket", "Int", 2, "Int", 1, "Int", 6, "Ptr") ; AF_INET=2, SOCK_STREAM=1, IPPROTO_TCP=6
		if (sock = -1 || sock = 0xFFFFFFFFFFFFFFFF)
		{
			DllCall("ws2_32\WSACleanup")
			return false
		}

		VarSetCapacity(optVal, 4, 0)
		NumPut(1, optVal, 0, "Int")
		DllCall("ws2_32\setsockopt", "Ptr", sock, "Int", 0xFFFF, "Int", 0x0004, "Ptr", &optVal, "Int", 4, "Int") ; SOL_SOCKET, SO_REUSEADDR

		VarSetCapacity(addr, 16, 0)
		NumPut(2, addr, 0, "UShort") ; AF_INET
		NumPut(DllCall("ws2_32\htons", "UShort", this.Port, "UShort"), addr, 2, "UShort")
		ip := DllCall("ws2_32\inet_addr", "AStr", this.Host, "UInt")
		NumPut(ip, addr, 4, "UInt")

		if (DllCall("ws2_32\bind", "Ptr", sock, "Ptr", &addr, "Int", 16, "Int") != 0)
		{
			DllCall("ws2_32\closesocket", "Ptr", sock)
			DllCall("ws2_32\WSACleanup")
			return false
		}

		if (DllCall("ws2_32\listen", "Ptr", sock, "Int", 16, "Int") != 0)
		{
			DllCall("ws2_32\closesocket", "Ptr", sock)
			DllCall("ws2_32\WSACleanup")
			return false
		}

		OnMessage(this.WM_SOCKET, this.SocketHandler)
		; FD_READ=1, FD_ACCEPT=8, FD_CLOSE=32 -> 41
		if (DllCall("ws2_32\WSAAsyncSelect", "Ptr", sock, "Ptr", A_ScriptHwnd, "UInt", this.WM_SOCKET, "Int", 41, "Int") != 0)
		{
			OnMessage(this.WM_SOCKET, this.SocketHandler, 0)
			DllCall("ws2_32\closesocket", "Ptr", sock)
			DllCall("ws2_32\WSACleanup")
			return false
		}

		this.ListenSocket := sock
		this.Running := true
		return true
	}

	Stop()
	{
		if (!this.Running)
			return
		OnMessage(this.WM_SOCKET, this.SocketHandler, 0)
		if (this.ListenSocket != -1)
		{
			DllCall("ws2_32\closesocket", "Ptr", this.ListenSocket)
			this.ListenSocket := -1
		}
		DllCall("ws2_32\WSACleanup")
		this.Running := false
	}

	OnSocketEvent(wParam, lParam)
	{
		event := lParam & 0xFFFF
		if (event = 8) ; FD_ACCEPT
		{
			clientSock := DllCall("ws2_32\accept", "Ptr", wParam, "Ptr", 0, "Ptr", 0, "Ptr")
			if (clientSock != -1 && clientSock != 0xFFFFFFFFFFFFFFFF)
			{
				; FD_READ=1 | FD_CLOSE=32 -> 33
				DllCall("ws2_32\WSAAsyncSelect", "Ptr", clientSock, "Ptr", A_ScriptHwnd, "UInt", this.WM_SOCKET, "Int", 33, "Int")
			}
		}
		else if (event = 1) ; FD_READ
		{
			this.HandleClientRead(wParam)
		}
		else if (event = 32) ; FD_CLOSE
		{
			DllCall("ws2_32\closesocket", "Ptr", wParam)
		}
		return 0
	}

	HandleClientRead(clientSock)
	{
		VarSetCapacity(buf, 4096, 0)
		bytes := DllCall("ws2_32\recv", "Ptr", clientSock, "Ptr", &buf, "Int", 4095, "Int", 0, "Int")
		if (bytes <= 0)
		{
			DllCall("ws2_32\closesocket", "Ptr", clientSock)
			return
		}

		req := StrGet(&buf, bytes, "UTF-8")
		firstLine := StrSplit(req, "`n", "`r")[1]
		parts := StrSplit(firstLine, " ")
		method := parts[1]
		rawPath := parts[2]
		path := StrSplit(rawPath, "?")[1]

		if (method = "OPTIONS")
		{
			this.SendResponse(clientSock, "204 No Content", "")
		}
		else if (method != "GET")
		{
			this.SendResponse(clientSock, "405 Method Not Allowed", AHK_JSON.Dump({"error": "Method Not Allowed"}))
		}
		else if (path = "/" || path = "/stats" || path = "/api/stats")
		{
			payload := this.Home.GetHomeStatsSnapshot()
			this.SendResponse(clientSock, "200 OK", AHK_JSON.Dump(payload))
		}
		else
		{
			this.SendResponse(clientSock, "404 Not Found", AHK_JSON.Dump({"error": "Not Found"}))
		}

		DllCall("ws2_32\closesocket", "Ptr", clientSock)
	}

	SendResponse(clientSock, status, body)
	{
		bodyLen := body != "" ? StrPut(body, "UTF-8") - 1 : 0
		headers := "HTTP/1.1 " . status . "`r`n"
			. "Content-Type: application/json; charset=utf-8`r`n"
			. "Content-Length: " . bodyLen . "`r`n"
			. "Access-Control-Allow-Origin: *`r`n"
			. "Access-Control-Allow-Methods: GET, OPTIONS`r`n"
			. "Connection: close`r`n`r`n"

		headerLen := StrPut(headers, "UTF-8") - 1
		totalLen := headerLen + bodyLen
		VarSetCapacity(outBuf, totalLen + 1, 0)
		StrPut(headers, &outBuf, headerLen, "UTF-8")
		if (bodyLen > 0)
			StrPut(body, &outBuf + headerLen, bodyLen, "UTF-8")

		sent := 0
		while (sent < totalLen)
		{
			n := DllCall("ws2_32\send", "Ptr", clientSock, "Ptr", &outBuf + sent, "Int", totalLen - sent, "Int", 0, "Int")
			if (n <= 0)
				break
			sent += n
		}
	}
}
