defmodule PaperForge.Release18TemplatesIntegrationsTest do
  use ExUnit.Case, async: true

  alias PaperForge.Document
  alias PaperForge.Integrations.LiveView
  alias PaperForge.Integrations.Oban
  alias PaperForge.Templates

  @sample_invoice %{
    invoice_number: "INV-2026-101",
    date: "2026-01-15",
    due_date: "2026-02-14",
    issuer: %{
      name: "PaperForge Inc.",
      address: "100 Beam Way, Austin, TX",
      email: "billing@paperforge.dev"
    },
    customer: %{
      name: "Acme Corp",
      address: "500 Market St, San Francisco, CA",
      email: "ap@acme.example"
    },
    items: [
      %{description: "Enterprise License", quantity: 1, unit_price: 2400.0, amount: 2400.0},
      %{description: "Priority Support", quantity: 2, unit_price: 300.0, amount: 600.0}
    ],
    subtotal: 3000.0,
    tax: 240.0,
    total: 3240.0,
    currency: "$",
    notes: "Please remit payment within 30 days.",
    qr_url: "https://pay.paperforge.dev/inv/INV-2026-101"
  }

  @sample_receipt %{
    receipt_number: "RCT-2026-042",
    date: "2026-01-16",
    payer: "Acme Corp",
    payee: "PaperForge Inc.",
    payment_method: "Visa ending in 4242",
    items: [
      %{description: "Enterprise License", quantity: 1, unit_price: 2400.0, amount: 2400.0}
    ],
    total: 2400.0,
    reference: "TXN-99887766",
    currency: "$"
  }

  @sample_statement %{
    account_name: "Acme Treasury",
    account_id: "ACCT-88421",
    period: "2026-01-01 to 2026-01-31",
    opening_balance: 10_000.0,
    closing_balance: 12_250.0,
    currency: "$",
    transactions: [
      %{
        date: "2026-01-05",
        description: "Client Retainer",
        debit: nil,
        credit: 3500.0,
        balance: 13_500.0
      },
      %{
        date: "2026-01-12",
        description: "Cloud Infrastructure",
        debit: 1250.0,
        credit: nil,
        balance: 12_250.0
      }
    ]
  }

  @sample_report %{
    title: "Q1 2026 Executive Report",
    subtitle: "Financial & Operational Performance",
    summary: "Revenue grew 31.4% quarter-over-quarter while maintaining 99.98% uptime.",
    kpis: [
      %{label: "ARR", value: "$4.8M", delta: "+31.4%", trend: :up},
      %{label: "Churn", value: "1.2%", delta: "-0.3%", trend: :down},
      %{label: "NPS", value: "74", delta: "0", trend: :flat}
    ],
    chart: %{
      type: :bar,
      title: "Monthly Revenue ($K)",
      series: [{"Jan", 380}, {"Feb", 410}, {"Mar", 460}]
    },
    table: %{
      headers: ["Region", "Accounts", "Revenue"],
      rows: [
        ["North America", "142", "$2.9M"],
        ["Europe", "88", "$1.4M"],
        ["APAC", "34", "$0.5M"]
      ]
    }
  }

  describe "PaperForge.Templates" do
    test "invoice/2 builds a deterministic PDF across themes and optional qr_url" do
      doc1 = Templates.invoice(@sample_invoice, theme: :corporate)
      doc2 = Templates.invoice(@sample_invoice, theme: :corporate)

      assert %Document{} = doc1
      pdf1 = PaperForge.to_binary(doc1)
      pdf2 = PaperForge.to_binary(doc2)

      assert pdf1 == pdf2
      assert String.starts_with?(pdf1, "%PDF-")
      assert String.contains?(pdf1, "%%EOF")

      for theme <- [:minimal, :editorial, :modern, :dark] do
        themed_pdf = @sample_invoice |> Templates.invoice(theme: theme) |> PaperForge.to_binary()
        assert String.starts_with?(themed_pdf, "%PDF-")
      end
    end

    test "invoice/2 supports auto_tag: true for PDF/UA structure" do
      doc = Templates.invoice(@sample_invoice, theme: :minimal, compress: false, auto_tag: true)
      pdf = PaperForge.to_binary(doc)

      assert String.contains?(pdf, "/StructTreeRoot")
      assert String.contains?(pdf, "/MarkInfo")
    end

    test "receipt/2 renders a valid deterministic payment receipt" do
      doc1 = Templates.receipt(@sample_receipt, theme: :modern)
      doc2 = Templates.receipt(@sample_receipt, theme: :modern)

      pdf1 = PaperForge.to_binary(doc1)
      pdf2 = PaperForge.to_binary(doc2)

      assert pdf1 == pdf2
      assert String.starts_with?(pdf1, "%PDF-")
      assert PaperForge.inspect_document(doc1).pages >= 1
    end

    test "statement/2 renders a valid account statement with KPIs and transactions" do
      doc = Templates.statement(@sample_statement, theme: :editorial)
      pdf = PaperForge.to_binary(doc)

      assert String.starts_with?(pdf, "%PDF-")
      assert PaperForge.inspect_document(doc).pages >= 1
    end

    test "report/2 renders executive KPIs, chart, summary, and table" do
      doc = Templates.report(@sample_report, theme: :corporate)
      pdf = PaperForge.to_binary(doc)

      assert String.starts_with?(pdf, "%PDF-")
      assert PaperForge.inspect_document(doc).pages >= 1
    end

    test "rejects unknown template options" do
      assert_raise ArgumentError, ~r/unknown template options/, fn ->
        Templates.invoice(@sample_invoice, bogus: true)
      end
    end
  end

  describe "PaperForge.Integrations.Oban" do
    test "job_args/3 produces JSON-serializable string-keyed map" do
      args = Oban.job_args(:invoice, @sample_invoice, theme: :corporate, compress: true)

      assert args["template"] == "invoice"
      assert is_map(args["params"])
      assert args["params"]["invoice_number"] == "INV-2026-101"
      assert args["options"] == %{"theme" => "corporate", "compress" => true}

      encoded = Jason.encode!(args)
      assert {:ok, decoded} = Jason.decode(encoded)
      assert decoded["template"] == "invoice"
    end

    test "perform_render/2 renders all built-in templates to binary" do
      cases = [
        {:invoice, @sample_invoice},
        {:receipt, @sample_receipt},
        {:statement, @sample_statement},
        {:report, @sample_report}
      ]

      for {template, data} <- cases do
        args =
          Oban.job_args(template, data, theme: :minimal) |> Jason.encode!() |> Jason.decode!()

        assert {:ok, pdf} = Oban.perform_render(args)
        assert String.starts_with?(pdf, "%PDF-")
      end
    end

    test "perform_render/2 writes to output_path when configured" do
      out_path =
        Path.join(
          System.tmp_dir!(),
          "paperforge_oban_test_#{System.unique_integer([:positive])}.pdf"
        )

      try do
        args = Oban.job_args(:receipt, @sample_receipt, output_path: out_path)
        assert {:ok, ^out_path} = Oban.perform_render(args)
        assert File.exists?(out_path)
        assert String.starts_with?(File.read!(out_path), "%PDF-")
      after
        File.rm(out_path)
      end
    end

    test "perform_render/2 supports .paperforge declarative templates" do
      template_path =
        Path.join(
          System.tmp_dir!(),
          "paperforge_oban_decl_#{System.unique_integer([:positive])}.paperforge"
        )

      template_json =
        Jason.encode!(%{
          "version" => "1",
          "blocks" => [
            %{"type" => "heading", "text" => "Hello {{name}}", "options" => %{"level" => 1}}
          ]
        })

      File.write!(template_path, template_json)

      try do
        args = Oban.job_args(template_path, %{"name" => "Oban"})
        assert {:ok, pdf} = Oban.perform_render(args)
        assert String.starts_with?(pdf, "%PDF-")
      after
        File.rm(template_path)
      end
    end

    test "perform_render/2 supports custom render_fun" do
      args = Oban.job_args("custom", %{"title" => "Custom Worker Doc"})

      assert {:ok, pdf} =
               Oban.perform_render(args,
                 render_fun: fn params ->
                   PaperForge.new()
                   |> PaperForge.flow(fn flow ->
                     PaperForge.Flow.heading(flow, params["title"])
                   end)
                 end
               )

      assert String.starts_with?(pdf, "%PDF-")
    end

    test "perform_render/2 returns error for unknown template without creating dynamic atoms" do
      unique_unknown = "definitely_unknown_template_#{System.unique_integer([:positive])}"

      args = %{"template" => unique_unknown, "params" => %{}, "options" => %{}}
      assert {:error, {:unknown_template, ^unique_unknown}} = Oban.perform_render(args)

      assert_raise ArgumentError, fn -> String.to_existing_atom(unique_unknown) end
    end

    test "perform_render/2 emits telemetry metadata" do
      handler_id = "oban-telemetry-test-#{System.unique_integer([:positive])}"
      parent = self()

      :telemetry.attach(
        handler_id,
        [:paperforge, :integrations, :oban, :render],
        &__MODULE__.forward_telemetry/4,
        parent
      )

      try do
        args = Oban.job_args(:invoice, @sample_invoice)
        assert {:ok, _pdf} = Oban.perform_render(args)

        assert_receive {:oban_telemetry, measurements, metadata}
        assert is_integer(measurements.duration)
        assert measurements.bytes > 0
        assert metadata.template == "invoice"
        assert metadata.output == :binary
        assert metadata.status == :ok
      after
        :telemetry.detach(handler_id)
      end
    end
  end

  describe "PaperForge.Integrations.LiveView" do
    test "data_uri/1 converts Document and PDF binary to base64 data URI" do
      doc = Templates.receipt(@sample_receipt)
      pdf = PaperForge.to_binary(doc)

      uri_from_doc = LiveView.data_uri(doc)
      uri_from_bin = LiveView.data_uri(pdf)

      assert uri_from_doc == uri_from_bin
      assert String.starts_with?(uri_from_doc, "data:application/pdf;base64,")

      "data:application/pdf;base64," <> encoded = uri_from_doc
      assert Base.decode64!(encoded) == pdf
    end

    test "render_preview/2 renders and measures preview payload from Document and function" do
      doc = Templates.invoice(@sample_invoice)

      assert {:ok, preview} = LiveView.render_preview(doc)
      assert String.starts_with?(preview.data_uri, "data:application/pdf;base64,")
      assert preview.bytes > 0
      assert preview.pages >= 1
      assert preview.render_ms >= 0.0

      assert {:ok, fn_preview} =
               LiveView.render_preview(fn -> {:ok, Templates.statement(@sample_statement)} end)

      assert fn_preview.pages >= 1
      assert fn_preview.bytes > 0

      assert {:error, :boom} = LiveView.render_preview(fn -> {:error, :boom} end)
    end

    test "iframe_attrs/2 returns clean HTML attributes for HEEx" do
      uri = "data:application/pdf;base64,JVBERi0="

      default_attrs = LiveView.iframe_attrs(uri)
      assert default_attrs.src == uri
      assert default_attrs.title == "PDF Preview"
      assert default_attrs.width == "100%"
      assert default_attrs.height == "600px"
      assert is_binary(default_attrs.style)

      custom_attrs =
        LiveView.iframe_attrs(uri,
          title: "Invoice Preview",
          width: "800px",
          height: "900px",
          style: "border: none;"
        )

      assert custom_attrs == %{
               src: uri,
               title: "Invoice Preview",
               width: "800px",
               height: "900px",
               style: "border: none;"
             }
    end
  end

  def forward_telemetry(_event, measurements, metadata, parent) do
    send(parent, {:oban_telemetry, measurements, metadata})
  end
end
