use mlua::{Lua, Table};
use pulldown_cmark::{Alignment, CodeBlockKind, Options, Parser, Tag, TagEnd};

use crate::{native_enum, native_fn, native_struct};

/// Name of this module under `dev`.
pub const NAME: &str = "markdown";

native_enum! {
    /// What an event of the parse is.
    pub enum Kind {
        /// The start of a construct, named by `tag`.
        Start = "start",
        /// The end of a construct, named by `tag`.
        End = "end",
        /// A run of text, in `text`.
        Text = "text",
        /// An inline code span, its text in `text`.
        Code = "code",
        /// Raw HTML, in `text`, from a block or from inside a line.
        Html = "html",
        /// A line break inside a paragraph.
        SoftBreak = "soft_break",
        /// A forced line break.
        HardBreak = "hard_break",
        /// A thematic break such as `---`.
        Rule = "rule",
    }
}

native_enum! {
    /// The construct a `start` or `end` event opens or closes.
    pub enum Name {
        /// A paragraph.
        Paragraph = "paragraph",
        /// A heading, with its depth in `level`.
        Heading = "heading",
        /// A block quote.
        Blockquote = "blockquote",
        /// A code block, with its info word in `lang` when fenced.
        CodeBlock = "code_block",
        /// A block of raw HTML.
        HtmlBlock = "html_block",
        /// A list, numbered from `first` when ordered.
        List = "list",
        /// An item of a list.
        Item = "item",
        /// Emphasis.
        Emphasis = "emphasis",
        /// Strong emphasis.
        Strong = "strong",
        /// A link, with its target in `url`.
        Link = "link",
        /// An image, with its source in `url`.
        Image = "image",
        /// A table, with its column alignments in `align`.
        Table = "table",
        /// The header row of a table.
        TableHead = "table_head",
        /// A body row of a table.
        TableRow = "table_row",
        /// A cell of a table row or header.
        TableCell = "table_cell",
        /// A construct dev does not switch on, which a parse never yields.
        Other = "other",
    }
}

native_enum! {
    /// How a table column aligns its cells.
    pub enum Align {
        /// No alignment given.
        None = "none",
        /// Flush left.
        Left = "left",
        /// Centered.
        Center = "center",
        /// Flush right.
        Right = "right",
    }
}

native_struct! {
    /// One event of a parse, in document order.
    pub struct Event {
        /// What the event is.
        pub kind: Kind,
        /// The construct a `start` or `end` event opens or closes.
        pub tag: Option<Name>,
        /// The text of a `text`, `code` or `html` event.
        pub text: Option<String>,
        /// The depth of a `heading` start, 1 for `#`.
        pub level: Option<u8>,
        /// The number a `list` start counts from when the list is ordered.
        pub first: Option<u64>,
        /// The first word of the info string of a fenced `code_block` start.
        pub lang: Option<String>,
        /// The target of a `link` start or the source of an `image` start.
        pub url: Option<String>,
        /// The alignment of each column of a `table` start.
        pub align: Option<Vec<Align>>,
        /// Whether a blank line comes right before the source of an `item` start.
        pub spaced: Option<bool>,
    }
}

/// Creates the `dev.markdown` module table.
///
/// # Errors
///
/// Returns the Lua error when the table cannot be created.
pub fn register(lua: &Lua) -> mlua::Result<Table> {
    let table = lua.create_table()?;
    parse::register(lua, NAME, &table)?;
    Ok(table)
}

/// Returns an event of `kind` with every other field empty.
fn blank(kind: Kind) -> Event {
    Event {
        kind,
        tag: None,
        text: None,
        level: None,
        first: None,
        lang: None,
        url: None,
        align: None,
        spaced: None,
    }
}

/// Returns a `start` or `end` event for the construct `name`.
fn tagged(kind: Kind, name: Name) -> Event {
    Event {
        tag: Some(name),
        ..blank(kind)
    }
}

/// Returns an event of `kind` that carries `text`.
fn texted(kind: Kind, text: &str) -> Event {
    Event {
        text: Some(text.to_owned()),
        ..blank(kind)
    }
}

/// Returns how a table column aligns, from the parser's word for it.
fn align_of(alignment: Alignment) -> Align {
    match alignment {
        Alignment::None => Align::None,
        Alignment::Left => Align::Left,
        Alignment::Center => Align::Center,
        Alignment::Right => Align::Right,
    }
}

/// Returns the `start` event of a construct.
fn start_of(tag: Tag<'_>) -> Event {
    match tag {
        Tag::Paragraph => tagged(Kind::Start, Name::Paragraph),
        Tag::Heading { level, .. } => Event {
            level: Some(level as u8),
            ..tagged(Kind::Start, Name::Heading)
        },
        Tag::BlockQuote(_) => tagged(Kind::Start, Name::Blockquote),
        Tag::CodeBlock(CodeBlockKind::Fenced(info)) => Event {
            lang: info.split_whitespace().next().map(str::to_owned),
            ..tagged(Kind::Start, Name::CodeBlock)
        },
        Tag::CodeBlock(CodeBlockKind::Indented) => tagged(Kind::Start, Name::CodeBlock),
        Tag::HtmlBlock => tagged(Kind::Start, Name::HtmlBlock),
        Tag::List(first) => Event {
            first,
            ..tagged(Kind::Start, Name::List)
        },
        Tag::Item => tagged(Kind::Start, Name::Item),
        Tag::Emphasis => tagged(Kind::Start, Name::Emphasis),
        Tag::Strong => tagged(Kind::Start, Name::Strong),
        Tag::Link { dest_url, .. } => Event {
            url: Some(dest_url.to_string()),
            ..tagged(Kind::Start, Name::Link)
        },
        Tag::Image { dest_url, .. } => Event {
            url: Some(dest_url.to_string()),
            ..tagged(Kind::Start, Name::Image)
        },
        Tag::Table(alignments) => Event {
            align: Some(alignments.into_iter().map(align_of).collect()),
            ..tagged(Kind::Start, Name::Table)
        },
        Tag::TableHead => tagged(Kind::Start, Name::TableHead),
        Tag::TableRow => tagged(Kind::Start, Name::TableRow),
        Tag::TableCell => tagged(Kind::Start, Name::TableCell),
        _ => tagged(Kind::Start, Name::Other),
    }
}

/// Returns the `end` event of a construct.
fn end_of(tag: TagEnd) -> Event {
    let name = match tag {
        TagEnd::Paragraph => Name::Paragraph,
        TagEnd::Heading(_) => Name::Heading,
        TagEnd::BlockQuote(_) => Name::Blockquote,
        TagEnd::CodeBlock => Name::CodeBlock,
        TagEnd::HtmlBlock => Name::HtmlBlock,
        TagEnd::List(_) => Name::List,
        TagEnd::Item => Name::Item,
        TagEnd::Emphasis => Name::Emphasis,
        TagEnd::Strong => Name::Strong,
        TagEnd::Link => Name::Link,
        TagEnd::Image => Name::Image,
        TagEnd::Table => Name::Table,
        TagEnd::TableHead => Name::TableHead,
        TagEnd::TableRow => Name::TableRow,
        TagEnd::TableCell => Name::TableCell,
        _ => Name::Other,
    };
    tagged(Kind::End, name)
}

/// Returns the event for one item of the parser's stream.
fn event_of(event: pulldown_cmark::Event<'_>) -> Event {
    match event {
        pulldown_cmark::Event::Start(tag) => start_of(tag),
        pulldown_cmark::Event::End(tag) => end_of(tag),
        pulldown_cmark::Event::Text(text)
        | pulldown_cmark::Event::InlineMath(text)
        | pulldown_cmark::Event::DisplayMath(text)
        | pulldown_cmark::Event::FootnoteReference(text) => texted(Kind::Text, &text),
        pulldown_cmark::Event::Code(text) => texted(Kind::Code, &text),
        pulldown_cmark::Event::Html(text) | pulldown_cmark::Event::InlineHtml(text) => {
            texted(Kind::Html, &text)
        }
        pulldown_cmark::Event::SoftBreak => blank(Kind::SoftBreak),
        pulldown_cmark::Event::HardBreak => blank(Kind::HardBreak),
        pulldown_cmark::Event::Rule => blank(Kind::Rule),
        pulldown_cmark::Event::TaskListMarker(_) => texted(Kind::Text, ""),
    }
}

/// Tells whether the line above the one holding byte `offset` of `source` is blank.
fn blank_above(source: &str, offset: usize) -> bool {
    let head = &source[..offset];
    let line_start = head.rfind('\n').map_or(0, |at| at + 1);
    if line_start == 0 {
        return false;
    }
    let above = &head[..line_start - 1];
    let above_start = above.rfind('\n').map_or(0, |at| at + 1);
    above[above_start..].trim().is_empty()
}

/// Parses `source` as Markdown with tables switched on and returns its events in order.
fn events_of(source: &str) -> Vec<Event> {
    Parser::new_ext(source, Options::ENABLE_TABLES)
        .into_offset_iter()
        .map(|(event, range)| {
            let mut event = event_of(event);
            if event.kind == Kind::Start && event.tag == Some(Name::Item) {
                event.spaced = Some(blank_above(source, range.start));
            }
            event
        })
        .collect()
}

native_fn! {
    /// Returns the events of a Markdown text in document order, with tables switched on.
    ///
    /// # Errors
    ///
    /// Raises when the text is not valid UTF-8.
    pub fn parse(_lua: &Lua, source: String) -> mlua::Result<Vec<Event>> {
        Ok(events_of(&source))
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    /// Returns the kind and tag of each event, written as `kind` or `kind:tag`.
    fn shape(source: &str) -> Vec<String> {
        events_of(source)
            .iter()
            .map(|event| match event.tag {
                Some(tag) => format!("{}:{}", event.kind.as_str(), tag.as_str()),
                None => event.kind.as_str().to_owned(),
            })
            .collect()
    }

    #[test]
    fn events_of_should_open_and_close_a_heading_around_its_text() {
        assert_eq!(
            shape("## Steps\n"),
            ["start:heading", "text", "end:heading"]
        );
        assert_eq!(events_of("## Steps\n")[0].level, Some(2));
    }

    #[test]
    fn events_of_should_number_an_ordered_list_and_leave_a_bullet_list_unnumbered() {
        assert_eq!(events_of("3. a\n")[0].first, Some(3));
        assert_eq!(events_of("- a\n")[0].first, None);
    }

    #[test]
    fn events_of_should_mark_an_item_that_a_blank_line_precedes() {
        let spaced: Vec<Option<bool>> = events_of("- a\n\n- b\n- c\n")
            .iter()
            .filter(|event| event.tag == Some(Name::Item) && event.kind == Kind::Start)
            .map(|event| event.spaced)
            .collect();
        assert_eq!(spaced, [Some(false), Some(true), Some(false)]);
    }

    #[test]
    fn events_of_should_name_the_first_word_of_a_fence_info_string() {
        let events = events_of("```luau extra\nx\n```\n");
        assert_eq!(events[0].lang.as_deref(), Some("luau"));
        assert_eq!(events[1].text.as_deref(), Some("x\n"));
    }

    #[test]
    fn events_of_should_open_a_table_with_one_alignment_per_column() {
        let events = events_of("| a | b |\n|:--|--:|\n| 1 | 2 |\n");
        assert_eq!(events[0].align, Some(vec![Align::Left, Align::Right]));
        assert_eq!(events[1].tag, Some(Name::TableHead));
    }

    #[test]
    fn events_of_should_name_a_centered_and_an_unaligned_column() {
        let events = events_of("| a | b |\n|:-:|---|\n| 1 | 2 |\n");
        assert_eq!(events[0].align, Some(vec![Align::Center, Align::None]));
    }

    #[test]
    fn blank_above_should_be_false_on_the_first_line() {
        assert!(!blank_above("- a\n", 0));
    }

    #[test]
    fn blank_above_should_see_a_whitespace_only_line_as_blank() {
        assert!(blank_above("- a\n  \n- b\n", 8));
    }

    #[test]
    fn blank_above_should_see_a_blank_line_that_ends_in_a_carriage_return() {
        assert!(blank_above("- a\r\n\r\n- b\r\n", 7));
    }

    #[test]
    fn blank_above_should_be_false_when_text_sits_above() {
        assert!(!blank_above("- a\n- b\n", 4));
    }

    #[test]
    fn events_of_should_report_a_code_span_apart_from_text() {
        assert_eq!(
            shape("a `b`\n"),
            ["start:paragraph", "text", "code", "end:paragraph"]
        );
    }

    #[test]
    fn events_of_should_keep_html_in_a_line_as_html_text() {
        let events = events_of("see <name> here\n");
        assert!(
            events
                .iter()
                .any(|event| event.kind == Kind::Html && event.text.as_deref() == Some("<name>"))
        );
    }
}
