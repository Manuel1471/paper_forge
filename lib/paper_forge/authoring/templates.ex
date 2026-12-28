defmodule PaperForge.Templates do
  @moduledoc """
  Ready-to-use executive document builders for common business workflows.

  Every builder accepts a data map (with atom or string keys) and optional
  keyword options (`:theme`, `:compress`, `:auto_tag`), returning a
  deterministic `PaperForge.Document.t()` ready for `PaperForge.to_binary/2`,
  `PaperForge.write/3`, or `PaperForge.render/2`.

  ## Options

  - `:theme` — built-in theme preset (`:corporate`, `:minimal`, `:editorial`,
    `:modern`, `:dark`), string preset name, or `%PaperForge.Theme{}` struct.
    Defaults to `:corporate`.
  - `:compress` — enables Flate stream compression. Defaults to `true`.
  - `:auto_tag` — applies PDF/UA structural tagging via
    `PaperForge.Compliance.prepare_pdf_ua/2` when `true`. Defaults to `false`.
  """

  alias PaperForge.Compliance
  alias PaperForge.Document
  alias PaperForge.Flow
  alias PaperForge.Theme

  @allowed_options [:theme, :compress, :auto_tag, :fonts]

  @trend_allowlist %{
    :up => :up,
    :down => :down,
    :flat => :flat,
    "up" => :up,
    "down" => :down,
    "flat" => :flat
  }

  @chart_type_allowlist %{
    :bar => :bar,
    :horizontal_bar => :horizontal_bar,
    :line => :line,
    :area => :area,
    :scatter => :scatter,
    :pie => :pie,
    :donut => :donut,
    "bar" => :bar,
    "horizontal_bar" => :horizontal_bar,
    "line" => :line,
    "area" => :area,
    "scatter" => :scatter,
    "pie" => :pie,
    "donut" => :donut
  }

  @doc """
  Builds a clean SaaS/business invoice document.

  ## Expected Data Keys

  - `:invoice_number` — invoice identifier (e.g. `"INV-2026-001"`)
  - `:date` — issue date string
  - `:due_date` — payment due date string
  - `:issuer` — issuer name string or map (`name`, `address`, `email`)
  - `:customer` — customer name string or map (`name`, `address`, `email`)
  - `:items` — list of line-item maps (`description`, `quantity`, `unit_price`, `amount`)
  - `:subtotal`, `:tax`, `:total` — numeric or formatted monetary amounts
  - `:currency` — currency prefix/symbol (defaults to `"$"`)
  - `:notes` — optional payment notes string
  - `:qr_url` — optional payment URL rendered as a vector QR code
  """
  @spec invoice(map(), keyword()) :: Document.t()
  def invoice(data, opts \\ []) when is_map(data) and is_list(opts) do
    config = resolve_options!(opts)
    invoice_number = fetch_str(data, :invoice_number, "invoice_number", "INV-0001")
    currency = fetch_str(data, :currency, "currency", "$")
    title = "Invoice #{invoice_number}"

    build_document(title, config, fn flow ->
      flow
      |> invoice_header(data, invoice_number, config.theme)
      |> Flow.divider(theme: config.theme)
      |> party_row(
        "From",
        field(data, :issuer, "issuer"),
        "Bill To",
        field(data, :customer, "customer"),
        config.theme
      )
      |> Flow.spacer(8)
      |> invoice_items_table(field(data, :items, "items", []), currency, config.theme)
      |> Flow.spacer(8)
      |> invoice_totals_box(data, currency, config.theme)
      |> maybe_notes_callout(field(data, :notes, "notes"), config.theme)
      |> maybe_qr_payment(field(data, :qr_url, "qr_url"), config.theme)
    end)
  end

  @doc """
  Builds a payment receipt document.

  ## Expected Data Keys

  - `:receipt_number` — receipt identifier (e.g. `"RCT-2026-042"`)
  - `:date` — payment date string
  - `:payer` — payer name string or map
  - `:payee` — payee name string or map
  - `:payment_method` — payment method description (e.g. `"Visa •••• 4242"`)
  - `:items` — list of item maps (`description`, `quantity`, `unit_price`, `amount`)
  - `:total` — total amount paid
  - `:reference` — transaction reference string
  - `:currency` — optional currency prefix/symbol (defaults to `"$"`)
  """
  @spec receipt(map(), keyword()) :: Document.t()
  def receipt(data, opts \\ []) when is_map(data) and is_list(opts) do
    config = resolve_options!(opts)
    receipt_number = fetch_str(data, :receipt_number, "receipt_number", "RCT-0001")
    currency = fetch_str(data, :currency, "currency", "$")
    title = "Receipt #{receipt_number}"

    build_document(title, config, fn flow ->
      flow
      |> receipt_header(data, receipt_number, config.theme)
      |> Flow.divider(theme: config.theme)
      |> party_row(
        "Paid By",
        field(data, :payer, "payer"),
        "Received By",
        field(data, :payee, "payee"),
        config.theme
      )
      |> Flow.spacer(6)
      |> receipt_payment_details(data, config.theme)
      |> Flow.spacer(8)
      |> invoice_items_table(field(data, :items, "items", []), currency, config.theme)
      |> Flow.spacer(8)
      |> Flow.callout(
        "Total Paid: #{format_money(field(data, :total, "total", 0), currency)}",
        title: "Payment Confirmed",
        variant: :success,
        theme: config.theme
      )
    end)
  end

  @doc """
  Builds an account or billing statement document.

  ## Expected Data Keys

  - `:account_name` — account holder name
  - `:account_id` — account identifier
  - `:period` — statement period string (e.g. `"2026-01-01 to 2026-01-31"`)
  - `:opening_balance` — opening balance amount
  - `:closing_balance` — closing balance amount
  - `:transactions` — list of transaction maps (`date`, `description`, `debit`, `credit`, `balance`)
  - `:currency` — optional currency prefix/symbol (defaults to `"$"`)
  """
  @spec statement(map(), keyword()) :: Document.t()
  def statement(data, opts \\ []) when is_map(data) and is_list(opts) do
    config = resolve_options!(opts)
    account_name = fetch_str(data, :account_name, "account_name", "Account Holder")
    account_id = fetch_str(data, :account_id, "account_id", "ACCT-0000")
    period = fetch_str(data, :period, "period", "")
    currency = fetch_str(data, :currency, "currency", "$")
    transactions = field(data, :transactions, "transactions", [])
    title = "Statement — #{account_name}"

    build_document(title, config, fn flow ->
      flow
      |> Flow.heading("ACCOUNT STATEMENT", level: 1)
      |> Flow.paragraph("Account: #{account_name} (#{account_id})", space_after: 2)
      |> maybe_period_paragraph(period)
      |> Flow.divider(theme: config.theme)
      |> statement_kpi_row(data, transactions, currency, config.theme)
      |> Flow.spacer(8)
      |> statement_transactions_table(transactions, currency, config.theme)
    end)
  end

  @doc """
  Builds an executive KPI, chart, and table report document.

  ## Expected Data Keys

  - `:title` — report title
  - `:subtitle` — optional subtitle
  - `:kpis` — optional list of KPI maps (`label`, `value`, `delta`, `trend`)
  - `:summary` — optional executive summary text
  - `:chart` — optional chart map (`type`, `title`, `series`)
  - `:table` — optional table map (`headers`, `rows`)
  """
  @spec report(map(), keyword()) :: Document.t()
  def report(data, opts \\ []) when is_map(data) and is_list(opts) do
    config = resolve_options!(opts)
    title = fetch_str(data, :title, "title", "Executive Report")
    subtitle = field(data, :subtitle, "subtitle")

    build_document(title, config, fn flow ->
      flow
      |> Flow.heading(title, level: 1)
      |> maybe_subtitle_paragraph(subtitle, config.theme)
      |> Flow.divider(theme: config.theme)
      |> maybe_summary_callout(field(data, :summary, "summary"), config.theme)
      |> maybe_kpis_row(field(data, :kpis, "kpis"), config.theme)
      |> maybe_report_chart(field(data, :chart, "chart"), config.theme)
      |> maybe_report_table(field(data, :table, "table"), config.theme)
    end)
  end

  # --- Shared Document Construction ---

  defp build_document(title, config, flow_fun) do
    doc =
      PaperForge.new(theme: config.theme, compress: config.compress)
      |> register_template_fonts(config.fonts)
      |> PaperForge.metadata(title: title, creator: "PaperForge")
      |> PaperForge.flow(flow_fun)

    if config.auto_tag do
      Compliance.prepare_pdf_ua(doc, title: title)
    else
      doc
    end
  end

  defp register_template_fonts(doc, []), do: doc

  defp register_template_fonts(doc, fonts) do
    Enum.reduce(fonts, doc, fn {font_key, font_opts}, current ->
      Document.register_font(current, font_key, font_opts)
    end)
  end

  defp resolve_options!(opts) do
    unknown = Keyword.keys(opts) -- @allowed_options

    if unknown != [] do
      raise ArgumentError,
            "unknown template options: #{inspect(unknown)}; allowed: #{inspect(@allowed_options)}"
    end

    theme =
      case Keyword.get(opts, :theme, :corporate) do
        %Theme{} = t -> t
        name when is_atom(name) or is_binary(name) -> Theme.get!(name)
        other -> raise ArgumentError, "invalid :theme option: #{inspect(other)}"
      end

    compress = validate_boolean!(Keyword.get(opts, :compress, true), :compress)
    auto_tag = validate_boolean!(Keyword.get(opts, :auto_tag, false), :auto_tag)
    fonts = validate_fonts!(Keyword.get(opts, :fonts, []))

    %{theme: theme, compress: compress, auto_tag: auto_tag, fonts: fonts}
  end

  defp validate_fonts!(fonts) when is_list(fonts) do
    if Enum.all?(fonts, fn
         {key, opts} when is_atom(key) and is_list(opts) -> true
         _ -> false
       end) do
      fonts
    else
      raise ArgumentError, "invalid :fonts option: expected keyword list of font options"
    end
  end

  defp validate_fonts!(other) do
    raise ArgumentError, "invalid :fonts option: #{inspect(other)}"
  end

  defp validate_boolean!(val, _key) when is_boolean(val), do: val

  defp validate_boolean!(val, key) do
    raise ArgumentError, "option #{inspect(key)} must be a boolean, got: #{inspect(val)}"
  end

  # --- Invoice Helpers ---

  defp invoice_header(flow, data, invoice_number, theme) do
    date = fetch_str(data, :date, "date", "")
    due_date = fetch_str(data, :due_date, "due_date", "")

    Flow.row(flow, [gap: 16], fn row ->
      row
      |> Flow.column([], fn col ->
        col
        |> Flow.heading("INVOICE", level: 1, space_before: 0, space_after: 4)
        |> Flow.badge(invoice_number, variant: :info, theme: theme)
      end)
      |> Flow.column([], fn col ->
        col
        |> maybe_meta_line("Issue Date", date, theme)
        |> maybe_meta_line("Due Date", due_date, theme)
      end)
    end)
  end

  defp invoice_items_table(flow, [], _currency, _theme), do: flow

  defp invoice_items_table(flow, items, currency, theme) when is_list(items) do
    rows =
      Enum.map(items, fn item ->
        [
          fetch_str(item, :description, "description", ""),
          to_string(field(item, :quantity, "quantity", 1)),
          format_money(field(item, :unit_price, "unit_price", 0), currency),
          format_money(field(item, :amount, "amount", 0), currency)
        ]
      end)

    table_opts =
      Theme.table_options(theme)
      |> Keyword.put(:repeat_header, true)

    Flow.table(flow, ["Description", "Qty", "Unit Price", "Amount"], rows, table_opts)
  end

  defp invoice_totals_box(flow, data, currency, theme) do
    subtotal = format_money(field(data, :subtotal, "subtotal", 0), currency)
    tax = format_money(field(data, :tax, "tax", 0), currency)
    total = format_money(field(data, :total, "total", 0), currency)
    heading_font = Map.get(theme.typography, :heading_font, :helvetica_bold)

    Flow.box(
      flow,
      [
        background_color: Theme.color(theme, :surface),
        border_color: Theme.color(theme, :border),
        border_width: 0.75,
        border_radius: Map.get(theme.radii, :card, 4),
        padding: Map.get(theme.spacing, :md, 12),
        space_after: 8
      ],
      fn box ->
        box
        |> Flow.paragraph("Subtotal: #{subtotal}", space_after: 3)
        |> Flow.paragraph("Tax: #{tax}", space_after: 6)
        |> Flow.paragraph("Total Due: #{total}",
          font: heading_font,
          size: 13,
          color: Theme.color(theme, :primary),
          space_after: 0
        )
      end
    )
  end

  defp maybe_notes_callout(flow, nil, _theme), do: flow
  defp maybe_notes_callout(flow, "", _theme), do: flow

  defp maybe_notes_callout(flow, notes, theme) do
    Flow.callout(flow, to_string(notes), title: "Notes", variant: :neutral, theme: theme)
  end

  defp maybe_qr_payment(flow, nil, _theme), do: flow
  defp maybe_qr_payment(flow, "", _theme), do: flow

  defp maybe_qr_payment(flow, qr_url, theme) when is_binary(qr_url) do
    flow
    |> Flow.spacer(6)
    |> Flow.paragraph("Scan to pay online:",
      size: 9,
      color: Theme.color(theme, :muted),
      space_after: 4
    )
    |> Flow.qr_code(qr_url, size: 72)
  end

  # --- Receipt Helpers ---

  defp receipt_header(flow, data, receipt_number, theme) do
    date = fetch_str(data, :date, "date", "")
    reference = fetch_str(data, :reference, "reference", "")

    Flow.row(flow, [gap: 16], fn row ->
      row
      |> Flow.column([], fn col ->
        col
        |> Flow.heading("PAYMENT RECEIPT", level: 1, space_before: 0, space_after: 4)
        |> Flow.badge("PAID", variant: :success, theme: theme)
      end)
      |> Flow.column([], fn col ->
        col
        |> maybe_meta_line("Receipt #", receipt_number, theme)
        |> maybe_meta_line("Date", date, theme)
        |> maybe_meta_line("Reference", reference, theme)
      end)
    end)
  end

  defp receipt_payment_details(flow, data, theme) do
    method = fetch_str(data, :payment_method, "payment_method", "N/A")
    reference = fetch_str(data, :reference, "reference", "")

    Flow.box(
      flow,
      [
        background_color: Theme.color(theme, :surface),
        border_color: Theme.color(theme, :border),
        border_width: 0.75,
        border_radius: Map.get(theme.radii, :card, 4),
        padding: Map.get(theme.spacing, :sm, 8)
      ],
      fn box ->
        box
        |> Flow.paragraph("Payment Method: #{method}", space_after: 2)
        |> maybe_meta_line("Transaction Ref", reference, theme)
      end
    )
  end

  # --- Statement Helpers ---

  defp maybe_period_paragraph(flow, ""), do: flow

  defp maybe_period_paragraph(flow, period) do
    Flow.paragraph(flow, "Statement Period: #{period}", space_after: 4)
  end

  defp statement_kpi_row(flow, data, transactions, currency, theme) do
    opening = format_money(field(data, :opening_balance, "opening_balance", 0), currency)
    closing = format_money(field(data, :closing_balance, "closing_balance", 0), currency)
    tx_count = if is_list(transactions), do: length(transactions), else: 0

    Flow.row(flow, [gap: 12], fn row ->
      row
      |> Flow.kpi_card("Opening Balance", opening, theme: theme)
      |> Flow.kpi_card("Closing Balance", closing, theme: theme)
      |> Flow.kpi_card("Transactions", Integer.to_string(tx_count), theme: theme)
    end)
  end

  defp statement_transactions_table(flow, [], _currency, _theme), do: flow

  defp statement_transactions_table(flow, transactions, currency, theme)
       when is_list(transactions) do
    rows =
      Enum.map(transactions, fn tx ->
        [
          fetch_str(tx, :date, "date", ""),
          fetch_str(tx, :description, "description", ""),
          format_optional_money(field(tx, :debit, "debit"), currency),
          format_optional_money(field(tx, :credit, "credit"), currency),
          format_money(field(tx, :balance, "balance", 0), currency)
        ]
      end)

    table_opts =
      Theme.table_options(theme)
      |> Keyword.put(:repeat_header, true)

    Flow.table(flow, ["Date", "Description", "Debit", "Credit", "Balance"], rows, table_opts)
  end

  # --- Report Helpers ---

  defp maybe_subtitle_paragraph(flow, nil, _theme), do: flow
  defp maybe_subtitle_paragraph(flow, "", _theme), do: flow

  defp maybe_subtitle_paragraph(flow, subtitle, theme) do
    Flow.paragraph(flow, to_string(subtitle),
      size: 11,
      color: Theme.color(theme, :muted),
      space_after: 6
    )
  end

  defp maybe_summary_callout(flow, nil, _theme), do: flow
  defp maybe_summary_callout(flow, "", _theme), do: flow

  defp maybe_summary_callout(flow, summary, theme) do
    Flow.callout(flow, to_string(summary),
      title: "Executive Summary",
      variant: :info,
      theme: theme
    )
  end

  defp maybe_kpis_row(flow, nil, _theme), do: flow
  defp maybe_kpis_row(flow, [], _theme), do: flow

  defp maybe_kpis_row(flow, kpis, theme) when is_list(kpis) do
    Flow.row(flow, [gap: 12], fn row ->
      Enum.reduce(kpis, row, fn kpi, acc ->
        label = fetch_str(kpi, :label, "label", "Metric")
        value = field(kpi, :value, "value", "0")
        delta = field(kpi, :delta, "delta")
        trend = resolve_trend(field(kpi, :trend, "trend", :flat))

        card_opts =
          [theme: theme, trend: trend]
          |> maybe_put_kw(:delta, delta)

        Flow.kpi_card(acc, label, value, card_opts)
      end)
    end)
  end

  defp maybe_report_chart(flow, nil, _theme), do: flow

  defp maybe_report_chart(flow, chart, theme) when is_map(chart) do
    series = normalize_chart_series(field(chart, :series, "series", []))

    if series == [] do
      flow
    else
      chart_type = resolve_chart_type(field(chart, :type, "type", :bar))
      chart_title = field(chart, :title, "title")

      chart_opts =
        Theme.chart_options(theme)
        |> Keyword.put(:chart_type, chart_type)
        |> maybe_put_kw(:title, chart_title)

      flow
      |> Flow.spacer(6)
      |> Flow.chart(series, chart_opts)
    end
  end

  defp maybe_report_table(flow, nil, _theme), do: flow

  defp maybe_report_table(flow, table, theme) when is_map(table) do
    headers = field(table, :headers, "headers", [])
    rows = field(table, :rows, "rows", [])

    if headers == [] do
      flow
    else
      table_opts =
        Theme.table_options(theme)
        |> Keyword.put(:repeat_header, true)

      flow
      |> Flow.spacer(8)
      |> Flow.table(headers, rows, table_opts)
    end
  end

  # --- Shared Formatting & Data Helpers ---

  defp party_row(flow, left_label, left_party, right_label, right_party, theme) do
    Flow.row(flow, [gap: 16], fn row ->
      row
      |> party_column(left_label, left_party, theme)
      |> party_column(right_label, right_party, theme)
    end)
  end

  defp party_column(flow, label, party, theme) do
    heading_font = Map.get(theme.typography, :heading_font, :helvetica_bold)
    lines = format_party_lines(party)

    Flow.column(flow, [], fn col ->
      col =
        Flow.paragraph(col, label,
          font: heading_font,
          size: 8.5,
          color: Theme.color(theme, :muted),
          space_after: 3
        )

      Enum.reduce(lines, col, fn line, acc ->
        Flow.paragraph(acc, line, space_after: 2)
      end)
    end)
  end

  defp format_party_lines(nil), do: ["—"]
  defp format_party_lines(text) when is_binary(text), do: [text]

  defp format_party_lines(map) when is_map(map) do
    [
      field(map, :name, "name"),
      field(map, :address, "address"),
      field(map, :email, "email")
    ]
    |> Enum.reject(&(is_nil(&1) or &1 == ""))
    |> Enum.map(&to_string/1)
    |> case do
      [] -> ["—"]
      lines -> lines
    end
  end

  defp format_party_lines(other), do: [to_string(other)]

  defp maybe_meta_line(flow, _label, "", _theme), do: flow
  defp maybe_meta_line(flow, _label, nil, _theme), do: flow

  defp maybe_meta_line(flow, label, value, theme) do
    Flow.paragraph(flow, "#{label}: #{value}",
      size: 9,
      color: Theme.color(theme, :muted),
      space_after: 2
    )
  end

  defp format_optional_money(nil, _currency), do: "—"
  defp format_optional_money("", _currency), do: "—"
  defp format_optional_money(amount, currency), do: format_money(amount, currency)

  defp format_money(amount, _currency) when is_binary(amount), do: amount

  defp format_money(amount, currency) when is_integer(amount) do
    "#{currency}#{:erlang.float_to_binary(amount * 1.0, decimals: 2)}"
  end

  defp format_money(amount, currency) when is_float(amount) do
    "#{currency}#{:erlang.float_to_binary(amount, decimals: 2)}"
  end

  defp format_money(amount, currency), do: "#{currency}#{amount}"

  defp resolve_trend(value) do
    Map.get(@trend_allowlist, value, :flat)
  end

  defp resolve_chart_type(value) do
    Map.get(@chart_type_allowlist, value, :bar)
  end

  defp normalize_chart_series(series) when is_list(series) do
    Enum.flat_map(series, fn
      {label, value} when is_number(value) ->
        [{to_string(label), value}]

      [label, value] when is_number(value) ->
        [{to_string(label), value}]

      %{label: label, value: value} when is_number(value) ->
        [{to_string(label), value}]

      %{"label" => label, "value" => value} when is_number(value) ->
        [{to_string(label), value}]

      _other ->
        []
    end)
  end

  defp normalize_chart_series(_other), do: []

  defp field(map, atom_key, string_key, default \\ nil) do
    case Map.fetch(map, atom_key) do
      {:ok, val} -> val
      :error -> Map.get(map, string_key, default)
    end
  end

  defp fetch_str(map, atom_key, string_key, default) do
    case field(map, atom_key, string_key, default) do
      nil -> default
      val -> to_string(val)
    end
  end

  defp maybe_put_kw(opts, _key, nil), do: opts
  defp maybe_put_kw(opts, key, value), do: Keyword.put(opts, key, value)
end
