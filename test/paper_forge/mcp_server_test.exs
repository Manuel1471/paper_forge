defmodule PaperForge.MCPServerTest do
  use ExUnit.Case, async: true

  alias PaperForge.MCP.Server

  @expected_tools [
    "list_capabilities",
    "render_html",
    "render_template",
    "render_declarative",
    "render_cfdi",
    "audit_pdf",
    "extract_pdf",
    "edit_pdf",
    "sign_pdf",
    "verify_signatures",
    "prepare_compliance"
  ]

  @signing_key Path.expand("../fixtures/signing_key.pem", __DIR__)
  @signing_cert Path.expand("../fixtures/signing_cert.pem", __DIR__)

  setup do
    tmp_dir =
      Path.join(
        System.tmp_dir!(),
        "paper_forge_mcp_test_#{System.unique_integer([:positive])}"
      )

    File.mkdir_p!(tmp_dir)
    on_exit(fn -> File.rm_rf!(tmp_dir) end)
    {:ok, tmp_dir: tmp_dir}
  end

  describe "MCP protocol lifecycle" do
    test "initialize returns protocol version, capabilities, and serverInfo" do
      {:reply, response} =
        Server.handle_message(%{
          "jsonrpc" => "2.0",
          "id" => 1,
          "method" => "initialize",
          "params" => %{}
        })

      assert response["jsonrpc"] == "2.0"
      assert response["id"] == 1
      assert response["result"]["protocolVersion"] == "2024-11-05"
      assert response["result"]["capabilities"] == %{"tools" => %{}}

      assert response["result"]["serverInfo"] == %{
               "name" => "paper_forge",
               "version" => "1.8.0"
             }
    end

    test "notifications/initialized returns :noreply" do
      assert :noreply ==
               Server.handle_message(%{
                 "jsonrpc" => "2.0",
                 "method" => "notifications/initialized"
               })
    end

    test "ping returns empty result map" do
      {:reply, response} =
        Server.handle_message(%{
          "jsonrpc" => "2.0",
          "id" => "ping-1",
          "method" => "ping"
        })

      assert response == %{"jsonrpc" => "2.0", "id" => "ping-1", "result" => %{}}
    end

    test "tools/list returns all 11 tools with valid JSON Schemas" do
      {:reply, response} =
        Server.handle_message(%{
          "jsonrpc" => "2.0",
          "id" => 2,
          "method" => "tools/list"
        })

      tools = response["result"]["tools"]
      assert length(tools) == 11
      assert Enum.map(tools, & &1["name"]) == @expected_tools

      for tool <- tools do
        assert is_binary(tool["name"]) and byte_size(tool["name"]) > 0
        assert is_binary(tool["description"]) and byte_size(tool["description"]) > 0
        schema = tool["inputSchema"]
        assert schema["type"] == "object"
        assert is_map(schema["properties"])
        assert is_list(schema["required"])
      end
    end

    test "handles parse errors, unknown methods, and unknown tools cleanly" do
      {:reply, parse_err} = Server.handle_message("{not valid json")
      assert parse_err["error"]["code"] == -32_700

      {:reply, method_err} =
        Server.handle_message(%{
          "jsonrpc" => "2.0",
          "id" => 3,
          "method" => "unknown/method"
        })

      assert method_err["error"]["code"] == -32_601

      {:reply, tool_err} =
        Server.handle_message(%{
          "jsonrpc" => "2.0",
          "id" => 4,
          "method" => "tools/call",
          "params" => %{"name" => "nonexistent_tool", "arguments" => %{}}
        })

      assert tool_err["error"]["code"] == -32_602
    end

    test "serve_stdio processes newline-delimited JSON-RPC over IO devices" do
      input_data =
        Jason.encode!(%{"jsonrpc" => "2.0", "id" => 1, "method" => "ping"}) <>
          "\n" <>
          Jason.encode!(%{"jsonrpc" => "2.0", "method" => "notifications/initialized"}) <>
          "\n"

      {:ok, input_io} = StringIO.open(input_data)
      {:ok, output_io} = StringIO.open("")

      assert :ok == Server.serve_stdio(input: input_io, output: output_io)

      {_in, written} = StringIO.contents(output_io)
      [line] = String.split(String.trim(written), "\n")
      assert Jason.decode!(line) == %{"jsonrpc" => "2.0", "id" => 1, "result" => %{}}
    end
  end

  describe "workspace_root path sandboxing" do
    test "rejects path traversal and absolute paths outside workspace_root", %{tmp_dir: tmp_dir} do
      opts = [workspace_root: tmp_dir]

      {:reply, traversal_resp} =
        call_tool(
          "render_html",
          %{
            "html" => "<p>Blocked</p>",
            "output_path" => "../escaped.pdf"
          },
          opts
        )

      assert traversal_resp["result"]["isError"] == true
      assert decode_tool_payload(traversal_resp)["error"] =~ "path_outside_workspace"

      {:reply, abs_resp} =
        call_tool(
          "audit_pdf",
          %{"path" => "/etc/passwd"},
          opts
        )

      assert abs_resp["result"]["isError"] == true
      assert decode_tool_payload(abs_resp)["error"] =~ "path_outside_workspace"

      sibling = tmp_dir <> "_sibling/out.pdf"

      {:reply, sibling_resp} =
        call_tool(
          "render_html",
          %{"html" => "<p>Blocked</p>", "output_path" => sibling},
          opts
        )

      assert sibling_resp["result"]["isError"] == true
      assert decode_tool_payload(sibling_resp)["error"] =~ "path_outside_workspace"
    end
  end

  describe "end-to-end tool calls" do
    test "list_capabilities returns full PaperForge v1.8.0 catalog" do
      {:reply, resp} = call_tool("list_capabilities", %{})
      assert resp["result"]["isError"] == false
      data = decode_tool_payload(resp)

      assert data["version"] == "1.8.0"
      assert "corporate" in data["themes"]
      assert "invoice" in data["templates"]
      assert "css_grid" in data["css_paged_media"]
      assert "pdf_a_3b" in data["compliance_profiles"]
      assert data["tools"] == @expected_tools
    end

    test "render_html with CSS Grid and @page counters, verified via audit_pdf and extract_pdf",
         %{
           tmp_dir: tmp_dir
         } do
      opts = [workspace_root: tmp_dir]
      html_out = Path.join(tmp_dir, "grid_report.pdf")

      html = """
      <!DOCTYPE html>
      <html>
        <head>
          <style>
            @page {
              size: A4;
              margin: 48pt;
              @bottom-right { content: "Page " counter(page) " of " counter(pages); }
            }
            .grid {
              display: grid;
              grid-template-columns: 1fr 1fr;
              gap: 12pt;
            }
            .card {
              padding: 10pt;
              border: 1pt solid #cbd5e1;
            }
          </style>
        </head>
        <body>
          <h1>Quarterly Engineering Summary</h1>
          <div class="grid">
            <div class="card">Throughput: 12000 docs/min</div>
            <div class="card">Latency P99: 14ms</div>
          </div>
        </body>
      </html>
      """

      {:reply, render_resp} =
        call_tool(
          "render_html",
          %{"html" => html, "output_path" => "grid_report.pdf", "compress" => true},
          opts
        )

      assert render_resp["result"]["isError"] == false
      render_data = decode_tool_payload(render_resp)
      assert render_data["path"] == html_out
      assert render_data["pages"] >= 1
      assert render_data["bytes"] > 100
      assert is_integer(render_data["render_ms"])
      assert File.regular?(html_out)

      {:reply, audit_resp} = call_tool("audit_pdf", %{"path" => "grid_report.pdf"}, opts)
      assert audit_resp["result"]["isError"] == false
      audit_data = decode_tool_payload(audit_resp)
      assert is_map(audit_data)

      {:reply, text_resp} =
        call_tool("extract_pdf", %{"path" => "grid_report.pdf", "mode" => "text"}, opts)

      assert text_resp["result"]["isError"] == false
      text_data = decode_tool_payload(text_resp)
      joined = Enum.map_join(text_data["result"], "\n", & &1["text"])
      assert joined =~ "Quarterly Engineering Summary"
      assert joined =~ "Throughput: 12000 docs/min"

      {:reply, search_resp} =
        call_tool(
          "extract_pdf",
          %{"path" => "grid_report.pdf", "mode" => "search", "query" => "Latency"},
          opts
        )

      assert search_resp["result"]["isError"] == false
      search_data = decode_tool_payload(search_resp)
      assert search_data["result"] != []
    end

    test "render_template renders invoice and prepare_compliance applies pdf_ua_1", %{
      tmp_dir: tmp_dir
    } do
      opts = [workspace_root: tmp_dir]

      {:reply, resp} =
        call_tool(
          "render_template",
          %{
            "template" => "invoice",
            "theme" => "modern",
            "output_path" => "invoice.pdf",
            "params" => %{
              "invoice_number" => "INV-2026-900",
              "date" => "2026-12-28",
              "issuer" => "Acme Cloud LLC",
              "customer" => "Globex Corp",
              "items" => [
                %{
                  "description" => "Enterprise Plan",
                  "quantity" => 1,
                  "unit_price" => 500,
                  "amount" => 500
                }
              ],
              "subtotal" => 500,
              "tax" => 80,
              "total" => 580
            }
          },
          opts
        )

      assert resp["result"]["isError"] == false
      data = decode_tool_payload(resp)
      assert data["template"] == "invoice"
      assert data["theme"] == "modern"
      assert data["pages"] == 1
      assert File.regular?(Path.join(tmp_dir, "invoice.pdf"))

      {:reply, ua_resp} =
        call_tool(
          "prepare_compliance",
          %{
            "profile" => "pdf_ua_1",
            "input_path" => "invoice.pdf",
            "output_path" => "invoice_ua.pdf",
            "title" => "Accessible Invoice",
            "lang" => "en-US"
          },
          opts
        )

      assert ua_resp["result"]["isError"] == false
      ua_data = decode_tool_payload(ua_resp)
      assert ua_data["profile"] == "pdf_ua_1"
      assert File.regular?(Path.join(tmp_dir, "invoice_ua.pdf"))
    end

    test "edit_pdf supports optimize, stamp, redact, and diff end-to-end", %{tmp_dir: tmp_dir} do
      opts = [workspace_root: tmp_dir]

      {:reply, _} =
        call_tool(
          "render_html",
          %{
            "html" => "<p>Customer email: alice@example.com</p><p>Account status: Active</p>",
            "output_path" => "base.pdf"
          },
          opts
        )

      {:reply, opt_resp} =
        call_tool(
          "edit_pdf",
          %{
            "operation" => "optimize",
            "input_path" => "base.pdf",
            "output_path" => "optimized.pdf",
            "level" => 6
          },
          opts
        )

      assert opt_resp["result"]["isError"] == false
      opt_data = decode_tool_payload(opt_resp)
      assert opt_data["operation"] == "optimize"
      assert is_map(opt_data["report"])

      {:reply, stamp_resp} =
        call_tool(
          "edit_pdf",
          %{
            "operation" => "stamp",
            "input_path" => "optimized.pdf",
            "output_path" => "stamped.pdf",
            "text" => "CONFIDENTIAL - Page {page}",
            "position" => "top_right",
            "opacity" => 0.8
          },
          opts
        )

      assert stamp_resp["result"]["isError"] == false
      assert File.regular?(Path.join(tmp_dir, "stamped.pdf"))

      {:reply, redact_resp} =
        call_tool(
          "edit_pdf",
          %{
            "operation" => "redact",
            "input_path" => "base.pdf",
            "output_path" => "redacted.pdf",
            "patterns" => ["emails"],
            "replacement" => "[REDACTED]"
          },
          opts
        )

      assert redact_resp["result"]["isError"] == false

      {:reply, extract_redacted} =
        call_tool("extract_pdf", %{"path" => "redacted.pdf", "mode" => "text"}, opts)

      redacted_text =
        extract_redacted
        |> decode_tool_payload()
        |> Map.fetch!("result")
        |> Enum.map_join("\n", & &1["text"])

      refute redacted_text =~ "alice@example.com"
      assert redacted_text =~ "[REDACTED]"

      {:reply, diff_resp} =
        call_tool(
          "edit_pdf",
          %{
            "operation" => "diff",
            "input_path" => "base.pdf",
            "other_path" => "redacted.pdf"
          },
          opts
        )

      assert diff_resp["result"]["isError"] == false
      diff_data = decode_tool_payload(diff_resp)
      assert diff_data["operation"] == "diff"
      assert is_map(diff_data["diff"])
    end

    test "sign_pdf and verify_signatures work end-to-end with pure-OTP signing", %{
      tmp_dir: tmp_dir
    } do
      pdf_path = Path.join(tmp_dir, "contract.pdf")
      signed_path = Path.join(tmp_dir, "contract_signed.pdf")

      {:reply, _} =
        call_tool("render_html", %{
          "html" => "<h1>Service Agreement</h1><p>Signed electronically.</p>",
          "output_path" => pdf_path
        })

      {:reply, sign_resp} =
        call_tool("sign_pdf", %{
          "input_path" => pdf_path,
          "output_path" => signed_path,
          "key_path" => @signing_key,
          "cert_path" => @signing_cert,
          "alg" => "RS256",
          "reason" => "MCP Approval",
          "location" => "Monterrey"
        })

      assert sign_resp["result"]["isError"] == false
      sign_data = decode_tool_payload(sign_resp)
      assert sign_data["signed"] == true
      assert File.regular?(signed_path)

      {:reply, verify_resp} =
        call_tool("verify_signatures", %{
          "path" => signed_path,
          "trust_store_paths" => [@signing_cert]
        })

      assert verify_resp["result"]["isError"] == false
      verify_data = decode_tool_payload(verify_resp)
      assert verify_data["count"] == 1
      assert verify_data["all_valid"] == true
      [sig] = verify_data["signatures"]
      assert sig["valid?"] == true
      assert sig["reason"] == "MCP Approval"
    end
  end

  describe "zero dynamic atom creation" do
    test "untrusted tool names, operations, themes, and param keys create zero atoms", %{
      tmp_dir: tmp_dir
    } do
      # Warm up error-formatting and dispatch paths first
      _ =
        Server.handle_message(%{
          "jsonrpc" => "2.0",
          "id" => 0,
          "method" => "tools/call",
          "params" => %{"name" => "warmup_unknown_tool", "arguments" => %{}}
        })

      for i <- 1..25 do
        suffix = "untrusted_mcp_#{System.unique_integer([:positive])}_#{i}"
        tool_name = "tool_#{suffix}"
        op_name = "op_#{suffix}"
        theme_name = "theme_#{suffix}"
        param_key = "key_#{suffix}"
        param_val = "value_#{suffix}"

        {:reply, _} =
          Server.handle_message(%{
            "jsonrpc" => "2.0",
            "id" => i,
            "method" => "tools/call",
            "params" => %{"name" => tool_name, "arguments" => %{}}
          })

        {:reply, _} =
          call_tool("edit_pdf", %{"operation" => op_name})

        {:reply, _} =
          call_tool(
            "render_template",
            %{
              "template" => "invoice",
              "theme" => theme_name,
              "output_path" => Path.join(tmp_dir, "never_written.pdf"),
              "params" => %{param_key => param_val}
            }
          )

        for candidate <- [tool_name, op_name, theme_name, param_key, param_val] do
          assert_raise ArgumentError, fn -> String.to_existing_atom(candidate) end
        end
      end
    end
  end

  defp call_tool(name, arguments, opts \\ []) do
    Server.handle_message(
      %{
        "jsonrpc" => "2.0",
        "id" => System.unique_integer([:positive]),
        "method" => "tools/call",
        "params" => %{"name" => name, "arguments" => arguments}
      },
      opts
    )
  end

  defp decode_tool_payload(response) do
    [%{"type" => "text", "text" => text}] = response["result"]["content"]
    Jason.decode!(text)
  end
end
