use std::collections::{BTreeMap, BTreeSet};
use std::fmt;

use full_moon::LuaVersion;
use full_moon::ast::luau::{
    GenericDeclaration, GenericParameterInfo, IndexedTypeInfo, TypeArgument, TypeDeclaration,
    TypeField, TypeFieldKey, TypeInfo,
};
use full_moon::ast::punctuated::Punctuated;
use full_moon::ast::{Call, Expression, FunctionArgs, FunctionBody, Parameter, Prefix, Stmt, Var};
use full_moon::node::Node;
use full_moon::tokenizer::{TokenReference, TokenType};

/// Prefix of every LuaLS class and alias dev writes.
const ROOT: &str = "dev";

/// Name of the file that holds the handle types of the native modules.
const HANDLES: &str = "handles.lua";

/// Why a Luau type or module could not be written as LuaLS annotations.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct LualsError {
    /// The module the problem is in, such as `board.core` or `os`.
    pub module: String,
    /// The line of the Luau source the problem is on, when it has one.
    pub line: Option<usize>,
    /// What has no LuaLS form.
    pub message: String,
}

impl fmt::Display for LualsError {
    fn fmt(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self.line {
            Some(line) => write!(formatter, "{}:{line}: {}", self.module, self.message),
            None => write!(formatter, "{}: {}", self.module, self.message),
        }
    }
}

impl std::error::Error for LualsError {}

/// One member of a native module or handle type, as the registered signature records list it.
#[derive(Clone, Debug)]
pub struct LualsMember {
    /// Module name under `dev`, or the handle type name when it starts uppercase.
    pub module: String,
    /// Function or member name inside the module.
    pub name: String,
    /// Luau function type, or the member's type.
    pub signature: String,
}

/// Returns the text of a token, trivia left out.
fn text(token: &TokenReference) -> String {
    token.token().to_string()
}

/// The type names, imports and generics a translation resolves against.
#[derive(Clone, Debug)]
struct Scope {
    /// Module name an error names.
    module: String,
    /// Prefix of every class and alias name the scope writes.
    prefix: String,
    /// Names of the types the module declares.
    declared: BTreeSet<String>,
    /// LuaLS module path of each local that holds a required dev module.
    imports: BTreeMap<String, String>,
    /// Names of the generics in effect.
    generics: Vec<String>,
}

impl Scope {
    /// Returns the error for `node`, with the line it starts on.
    fn fail<N: Node>(&self, node: &N, message: &str) -> LualsError {
        LualsError {
            module: self.module.clone(),
            line: node.start_position().map(|position| position.line()),
            message: message.to_owned(),
        }
    }

    /// Returns the LuaLS name of the Luau type name `name`.
    fn name(&self, name: &str) -> String {
        if self.generics.iter().any(|generic| generic == name) {
            return name.to_owned();
        }
        if self.declared.contains(name) {
            return format!("{}.{name}", self.prefix);
        }
        match name {
            "unknown" | "buffer" => "any",
            "never" => "nil",
            other => other,
        }
        .to_owned()
    }

    /// Returns this scope with the generic names of `generics` added.
    fn scoped(&self, generics: Option<&GenericDeclaration>) -> Result<Self, LualsError> {
        let mut scope = self.clone();
        for parameter in generics
            .into_iter()
            .flat_map(|declaration| declaration.generics())
        {
            match parameter.parameter() {
                GenericParameterInfo::Name(name) => scope.generics.push(text(name)),
                other => return Err(self.fail(other, "a generic pack has no LuaLS form")),
            }
        }
        Ok(scope)
    }

    /// Returns the type in parentheses when a suffix would bind to only part of it.
    fn grouped(&self, info: &TypeInfo) -> Result<String, LualsError> {
        let rendered = self.ty(info)?;
        let compound = matches!(
            info,
            TypeInfo::Callback { .. } | TypeInfo::Union(_) | TypeInfo::Optional { .. }
        );
        Ok(if compound {
            format!("({rendered})")
        } else {
            rendered
        })
    }

    /// Returns the comma separated LuaLS forms of the type arguments of a generic type.
    fn arguments(&self, generics: &Punctuated<TypeInfo>) -> Result<String, LualsError> {
        let parts: Result<Vec<String>, LualsError> =
            generics.iter().map(|info| self.ty(info)).collect();
        Ok(parts?.join(", "))
    }

    /// Returns the LuaLS form of a Luau type.
    fn ty(&self, info: &TypeInfo) -> Result<String, LualsError> {
        match info {
            TypeInfo::Basic(token) => Ok(self.name(&text(token))),
            TypeInfo::String(token) => Ok(match token.token().token_type() {
                TokenType::StringLiteral { literal, .. } => format!("\"{literal}\""),
                _ => text(token),
            }),
            TypeInfo::Boolean(token) => Ok(text(token)),
            TypeInfo::Optional { base, .. } => Ok(format!("{}?", self.grouped(base)?)),
            TypeInfo::Array { type_info, .. } => Ok(format!("{}[]", self.grouped(type_info)?)),
            TypeInfo::Union(union) => {
                let parts: Result<Vec<String>, LualsError> = union
                    .types()
                    .iter()
                    .map(|member| match member {
                        TypeInfo::Callback { .. } => self.grouped(member),
                        other => self.ty(other),
                    })
                    .collect();
                Ok(parts?.join(" | "))
            }
            TypeInfo::Callback {
                generics,
                arguments,
                return_type,
                ..
            } => self.function(generics.as_ref(), arguments, return_type),
            TypeInfo::Table { fields, .. } => self.table(fields),
            TypeInfo::Generic { base, generics, .. } => Ok(format!(
                "{}<{}>",
                self.name(&text(base)),
                self.arguments(generics)?
            )),
            TypeInfo::Module {
                module, type_info, ..
            } => {
                let alias = text(module);
                let path = self.imports.get(&alias).cloned().unwrap_or(alias);
                match type_info.as_ref() {
                    IndexedTypeInfo::Basic(base) => Ok(format!("{path}.{}", text(base))),
                    IndexedTypeInfo::Generic { base, generics, .. } => Ok(format!(
                        "{path}.{}<{}>",
                        text(base),
                        self.arguments(generics)?
                    )),
                    other => Err(self.fail(other, "this indexed type has no LuaLS form")),
                }
            }
            TypeInfo::Intersection(_) | TypeInfo::Typeof { .. } => Ok("any".to_owned()),
            TypeInfo::Tuple { types, .. } if types.len() == 1 => {
                let inner = types.iter().next().map(|inner| self.grouped(inner));
                inner.unwrap_or_else(|| Err(self.fail(info, "an empty tuple has no LuaLS form")))
            }
            TypeInfo::Tuple { .. } => Err(self.fail(info, "a tuple type has no LuaLS form")),
            TypeInfo::GenericPack { .. } | TypeInfo::VariadicPack { .. } => {
                Err(self.fail(info, "a generic pack has no LuaLS form"))
            }
            TypeInfo::Variadic { .. } => Err(self.fail(
                info,
                "a variadic type has a LuaLS form only as a parameter or a return",
            )),
            other => Err(self.fail(other, "this type has no LuaLS form")),
        }
    }

    /// Returns the LuaLS form of a table type, `table<K, V>` or an inline shape.
    fn table(&self, fields: &Punctuated<TypeField>) -> Result<String, LualsError> {
        let mut index = None;
        let mut named = Vec::new();
        for field in fields {
            match field.key() {
                TypeFieldKey::Name(name) => {
                    named.push(format!("{}: {}", text(name), self.ty(field.value())?));
                }
                TypeFieldKey::IndexSignature { inner, .. } => {
                    index = Some((self.ty(inner)?, self.ty(field.value())?));
                }
                other => return Err(self.fail(other, "this table key has no LuaLS form")),
            }
        }
        match (index, named.is_empty()) {
            (Some((key, value)), _) => Ok(format!("table<{key}, {value}>")),
            (None, true) => Ok("table".to_owned()),
            (None, false) => Ok(format!("{{ {} }}", named.join(", "))),
        }
    }

    /// Returns the comma separated LuaLS forms of a function's return types.
    fn returns(&self, info: &TypeInfo) -> Result<String, LualsError> {
        let pieces: Vec<&TypeInfo> = match info {
            TypeInfo::Tuple { types, .. } => types.iter().collect(),
            other => vec![other],
        };
        let mut rendered = Vec::new();
        for piece in pieces {
            match piece {
                TypeInfo::Variadic { type_info, .. } => rendered.push(self.ty(type_info)?),
                TypeInfo::Basic(token) if text(token) == "never" => {}
                other => rendered.push(self.ty(other)?),
            }
        }
        Ok(rendered.join(", "))
    }

    /// Returns the `fun(...)` form from rendered parameters and return types.
    fn fun(&self, params: &[String], returns: &str) -> String {
        if returns.is_empty() {
            format!("fun({})", params.join(", "))
        } else {
            format!("fun({}): {returns}", params.join(", "))
        }
    }

    /// Returns the `fun(...)` form of a Luau function type.
    fn function(
        &self,
        generics: Option<&GenericDeclaration>,
        arguments: &Punctuated<TypeArgument>,
        return_type: &TypeInfo,
    ) -> Result<String, LualsError> {
        let scope = self.scoped(generics)?;
        let mut params = Vec::new();
        for (index, argument) in arguments.iter().enumerate() {
            let name = argument
                .name()
                .map_or_else(|| format!("arg{}", index + 1), |(name, _)| text(name));
            match argument.type_info() {
                TypeInfo::Variadic { type_info, .. } => {
                    params.push(format!("...: {}", scope.ty(type_info)?));
                }
                other => params.push(format!("{name}: {}", scope.ty(other)?)),
            }
        }
        Ok(self.fun(&params, &scope.returns(return_type)?))
    }

    /// Returns the `---@class` or `---@alias` lines of a type declaration.
    fn declaration(&self, declaration: &TypeDeclaration) -> Result<String, LualsError> {
        let scope = self.scoped(declaration.generics())?;
        let names = scope.generics[self.generics.len()..].join(", ");
        let generics = if names.is_empty() {
            String::new()
        } else {
            format!("<{names}>")
        };
        let name = format!(
            "{}.{}{generics}",
            self.prefix,
            text(declaration.type_name())
        );
        let body = declaration.type_definition();
        if let TypeInfo::Table { fields, .. } = body {
            let named = fields
                .iter()
                .any(|field| matches!(field.key(), TypeFieldKey::Name(_)));
            if named {
                let mut lines = vec![format!("---@class {name}")];
                for field in fields {
                    let key = match field.key() {
                        TypeFieldKey::Name(key) => text(key),
                        TypeFieldKey::IndexSignature { inner, .. } => {
                            format!("[{}]", scope.ty(inner)?)
                        }
                        other => return Err(self.fail(other, "this table key has no LuaLS form")),
                    };
                    lines.push(format!("---@field {key} {}", scope.ty(field.value())?));
                }
                return Ok(lines.join("\n"));
            }
        }
        Ok(format!("---@alias {name} {}", scope.ty(body)?))
    }

    /// Returns the `---@field` line of a function the module sets on its table.
    fn function_field(&self, name: &str, body: &FunctionBody) -> Result<String, LualsError> {
        let scope = self.scoped(body.generics())?;
        let mut params = Vec::new();
        for (parameter, specifier) in body.parameters().iter().zip(body.type_specifiers()) {
            let rendered = match specifier {
                Some(specifier) => scope.ty(specifier.type_info())?,
                None => "any".to_owned(),
            };
            match parameter {
                Parameter::Name(name) => params.push(format!("{}: {rendered}", text(name))),
                Parameter::Ellipsis(_) => params.push(format!("...: {rendered}")),
                other => return Err(self.fail(other, "this parameter has no LuaLS form")),
            }
        }
        let returns = match body.return_type() {
            Some(specifier) => scope.returns(specifier.type_info())?,
            None => String::new(),
        };
        Ok(format!("---@field {name} {}", self.fun(&params, &returns)))
    }
}

/// Returns the module path a `require("@dev/PATH")` expression names, with dots for slashes.
fn required(expression: &Expression) -> Option<String> {
    let Expression::FunctionCall(call) = expression else {
        return None;
    };
    let Prefix::Name(callee) = call.prefix() else {
        return None;
    };
    let mut suffixes = call.suffixes();
    let (Some(full_moon::ast::Suffix::Call(Call::AnonymousCall(args))), None) =
        (suffixes.next(), suffixes.next())
    else {
        return None;
    };
    let FunctionArgs::Parentheses { arguments, .. } = args.as_ref() else {
        return None;
    };
    let Some(Expression::String(argument)) = arguments.iter().next() else {
        return None;
    };
    let TokenType::StringLiteral { literal, .. } = argument.token().token_type() else {
        return None;
    };
    (text(callee) == "require")
        .then(|| {
            literal
                .strip_prefix("@dev/")
                .map(|path| path.replace('/', "."))
        })
        .flatten()
}

/// Returns the name of the table a module returns, such as `M`.
fn returned(block: &full_moon::ast::Block) -> Option<String> {
    let full_moon::ast::LastStmt::Return(statement) = block.last_stmt()? else {
        return None;
    };
    match statement.returns().iter().next()? {
        Expression::Var(Var::Name(name)) => Some(text(name)),
        _ => None,
    }
}

/// Parses Luau source, naming `module` in the error when it does not parse.
fn parse(module: &str, source: &str) -> Result<full_moon::ast::Ast, LualsError> {
    full_moon::parse_fallible(source, LuaVersion::luau())
        .into_result()
        .map_err(|errors| LualsError {
            module: module.to_owned(),
            line: None,
            message: errors.first().map_or_else(
                || "the source does not parse".to_owned(),
                ToString::to_string,
            ),
        })
}

/// Returns the scope of a module: the types it declares and the dev modules it requires.
fn module_scope(module: &str, block: &full_moon::ast::Block) -> Scope {
    let mut scope = Scope {
        module: module.to_owned(),
        prefix: format!("{ROOT}.{module}"),
        declared: BTreeSet::new(),
        imports: BTreeMap::new(),
        generics: Vec::new(),
    };
    for stmt in block.stmts() {
        match stmt {
            Stmt::TypeDeclaration(declaration) => {
                scope.declared.insert(text(declaration.type_name()));
            }
            Stmt::ExportedTypeDeclaration(exported) => {
                let declaration = exported.type_declaration();
                scope.declared.insert(text(declaration.type_name()));
            }
            Stmt::LocalAssignment(local) => {
                for (name, expression) in local.names().iter().zip(local.expressions()) {
                    if let Some(path) = required(expression) {
                        scope.imports.insert(text(name), format!("{ROOT}.{path}"));
                    }
                }
            }
            _ => {}
        }
    }
    scope
}

/// Writes the LuaLS `---@meta` file of the Luau module `module`, such as `board.core`.
///
/// The file holds a `---@class` or `---@alias` for each type the module declares and one
/// `---@field` for each `function M.name` the module sets on the table it returns. A parameter
/// with no Luau annotation is `any`.
///
/// # Errors
///
/// Returns the module and the line of a type with no LuaLS form, or the module and the parse
/// error when the source is not Luau.
pub fn render_module(module: &str, source: &str) -> Result<String, LualsError> {
    let ast = parse(module, source)?;
    let block = ast.nodes();
    let scope = module_scope(module, block);

    // Write each declared type, and each function set on the returned table
    let table = returned(block);
    let mut types = Vec::new();
    let mut fields = Vec::new();
    for stmt in block.stmts() {
        match stmt {
            Stmt::TypeDeclaration(declaration) => types.push(scope.declaration(declaration)?),
            Stmt::ExportedTypeDeclaration(exported) => {
                types.push(scope.declaration(exported.type_declaration())?);
            }
            Stmt::FunctionDeclaration(function) => {
                let name = function.name();
                let names: Vec<String> = name.names().iter().map(text).collect();
                if name.method_name().is_none()
                    && names.len() == 2
                    && table.as_deref() == names.first().map(String::as_str)
                {
                    fields.push(scope.function_field(&names[1], function.body())?);
                }
            }
            _ => {}
        }
    }

    // Put the types first, then the class of the module itself
    let mut out = vec!["---@meta".to_owned()];
    out.extend(types);
    let mut class = vec![format!("---@class {}", scope.prefix)];
    class.extend(fields);
    class.push("local M = {}".to_owned());
    out.push(class.join("\n"));
    out.push("return M".to_owned());
    Ok(out.join("\n\n") + "\n")
}

/// The members of each native module, and of each handle type, by name.
type Groups<'a> = BTreeMap<&'a str, Vec<&'a LualsMember>>;

/// Splits the members into the native modules and the handle types, leaving out private ones.
fn native_groups(members: &[LualsMember]) -> (Groups<'_>, Groups<'_>) {
    let mut modules = Groups::new();
    let mut handles = Groups::new();
    for member in members
        .iter()
        .filter(|member| !member.module.starts_with('_'))
    {
        let group = if member.module.starts_with(char::is_uppercase) {
            &mut handles
        } else {
            &mut modules
        };
        group
            .entry(member.module.as_str())
            .or_default()
            .push(member);
    }
    (modules, handles)
}

/// Writes the LuaLS `---@meta` files of the native modules and their handle types.
///
/// The map is keyed by file name: `NAME.lua` for each module and `handles.lua` for the handle
/// types. A member whose module starts with an underscore is left out. Each signature goes
/// through the translator the Luau modules use.
///
/// # Errors
///
/// Returns the module and member whose signature has no LuaLS form.
pub fn render_native(members: &[LualsMember]) -> Result<BTreeMap<String, String>, LualsError> {
    let (modules, handles) = native_groups(members);

    // Write a class for each module and handle type, the handle types into one file
    let declared: BTreeSet<String> = handles.keys().map(|name| (*name).to_owned()).collect();
    let mut files = BTreeMap::new();
    let mut handle_blocks = Vec::new();
    for (group, is_handle) in [(&modules, false), (&handles, true)] {
        for (name, entries) in group {
            let scope = Scope {
                module: (*name).to_owned(),
                prefix: ROOT.to_owned(),
                declared: declared.clone(),
                imports: BTreeMap::new(),
                generics: Vec::new(),
            };
            let mut sorted = entries.clone();
            sorted.sort_by(|left, right| left.name.cmp(&right.name));
            let mut lines = vec![format!("---@class {ROOT}.{name}")];
            for member in sorted {
                lines.push(format!(
                    "---@field {} {}",
                    member.name,
                    native_type(&scope, member)?
                ));
            }
            if is_handle {
                handle_blocks.push(lines.join("\n"));
            } else {
                lines.push("local M = {}".to_owned());
                let body = format!("---@meta\n\n{}\n\nreturn M\n", lines.join("\n"));
                files.insert(format!("{name}.lua"), body);
            }
        }
    }
    if !handle_blocks.is_empty() {
        files.insert(
            HANDLES.to_owned(),
            format!("---@meta\n\n{}\n", handle_blocks.join("\n\n")),
        );
    }
    Ok(files)
}

/// Returns the LuaLS form of one native member's Luau signature.
fn native_type(scope: &Scope, member: &LualsMember) -> Result<String, LualsError> {
    let source = format!("type T = {}", member.signature);
    let failure = |message: String| LualsError {
        module: format!("{}.{}", member.module, member.name),
        line: None,
        message,
    };
    let ast = full_moon::parse_fallible(&source, LuaVersion::luau())
        .into_result()
        .map_err(|errors| {
            failure(errors.first().map_or_else(
                || "the signature does not parse".to_owned(),
                ToString::to_string,
            ))
        })?;
    let declaration = ast
        .nodes()
        .stmts()
        .find_map(|stmt| match stmt {
            Stmt::TypeDeclaration(declaration) => Some(declaration),
            _ => None,
        })
        .ok_or_else(|| failure("the signature is not a type".to_owned()))?;
    scope
        .ty(declaration.type_definition())
        .map_err(|error| failure(error.message))
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::embed;

    fn member(module: &str, name: &str, signature: &str) -> LualsMember {
        LualsMember {
            module: module.to_owned(),
            name: name.to_owned(),
            signature: signature.to_owned(),
        }
    }

    fn embedded_files(dir: &str, out: &mut Vec<(String, String)>) {
        for name in embed::entries(dir).unwrap_or_default() {
            let path = format!("{dir}/{name}");
            match embed::file(&path) {
                Some(bytes) => out.push((path, String::from_utf8_lossy(bytes).into_owned())),
                None => embedded_files(&path, out),
            }
        }
    }

    fn assert_known_forms(label: &str, text: &str) {
        assert!(
            text.starts_with("---@meta\n"),
            "{label} must start with ---@meta"
        );
        let parsed = full_moon::parse_fallible(text, LuaVersion::lua51()).into_result();
        assert!(parsed.is_ok(), "{label} is not Lua: {parsed:?}");
        for line in text.lines().filter(|line| line.starts_with("---")) {
            let known = ["---@meta", "---@class ", "---@field ", "---@alias "]
                .iter()
                .any(|form| line.starts_with(form));
            assert!(known, "{label} holds an unknown annotation: {line}");
        }
    }

    #[test]
    fn render_module_should_write_a_class_for_a_table_type_and_a_field_per_function() {
        let source = "local M = {}\nexport type Opts = { name: string, sizes: { number }?, mode: (\"a\" | \"b\")? }\nfunction M.run(opts: Opts, ...: string): (boolean, string?)\nend\nreturn M\n";
        let text = render_module("tool", source).unwrap();
        assert!(text.starts_with("---@meta\n"));
        assert!(text.contains(
            "---@class dev.tool.Opts\n---@field name string\n---@field sizes number[]?\n---@field mode (\"a\" | \"b\")?"
        ));
        assert!(text.contains(
            "---@class dev.tool\n---@field run fun(opts: dev.tool.Opts, ...: string): boolean, string?"
        ));
    }

    #[test]
    fn render_module_should_write_a_map_and_a_function_type_as_an_alias() {
        let source = "type Names = { [string]: number }\ntype Hook = (string, number) -> ()\ntype Either = Names | Hook | () -> string\nreturn {}\n";
        let text = render_module("tool", source).unwrap();
        assert!(text.contains("---@alias dev.tool.Names table<string, number>"));
        assert!(text.contains("---@alias dev.tool.Hook fun(arg1: string, arg2: number)"));
        assert!(text.contains(
            "---@alias dev.tool.Either dev.tool.Names | dev.tool.Hook | (fun(): string)"
        ));
    }

    #[test]
    fn render_module_should_resolve_a_type_of_a_required_dev_module() {
        let source = "local cmd = require(\"@dev/board/core\")\ntype Held = { card: cmd.Card, all: { cmd.Card } }\nreturn {}\n";
        let text = render_module("tool", source).unwrap();
        assert!(text.contains("---@field card dev.board.core.Card"));
        assert!(text.contains("---@field all dev.board.core.Card[]"));
    }

    #[test]
    fn render_module_should_write_the_command_spec_with_each_field_in_its_luau_type() {
        let source = include_str!("../luau/dev/command.luau");
        let text = render_module("command", source).unwrap();
        assert!(text.contains("---@class dev.command.Spec\n"));
        assert!(text.contains("---@field summary string?"));
        assert!(text.contains("---@field flags dev.command.Flag[]?"));
        assert!(text.contains("---@field fetch dev.command.Fetch?"));
        assert!(text.contains(
            "---@class dev.command.Fetch\n---@field job string\n---@field file string\n"
        ));
        assert!(
            text.contains("---@field kind (\"string\" | \"number\" | \"duration\" | \"boolean\")?")
        );
    }

    #[test]
    fn render_module_should_name_the_module_and_line_of_a_type_with_no_luals_form() {
        let source = "local M = {}\n\nexport type Packed<T...> = { values: T }\nreturn M\n";
        let error = render_module("board.core", source).unwrap_err();
        assert_eq!(error.module, "board.core");
        assert_eq!(error.line, Some(3));
        assert!(error.to_string().starts_with("board.core:3: "), "{error}");
    }

    #[test]
    fn render_module_should_refuse_a_generic_pack_in_a_function_type() {
        let source = "type Call = (...number) -> T...\nreturn {}\n";
        let error = render_module("tool", source).unwrap_err();
        assert_eq!(error.line, Some(1));
        assert!(error.message.contains("generic pack"), "{error}");
    }

    #[test]
    fn render_module_should_refuse_a_variadic_type_outside_a_parameter_or_return() {
        let source = "type Rest = Wrap<...number>\nreturn {}\n";
        let error = render_module("tool", source).unwrap_err();
        assert_eq!(error.line, Some(1), "{error}");
        assert!(error.message.contains("variadic"), "{error}");
    }

    #[test]
    fn render_module_should_report_a_source_that_does_not_parse() {
        let error = render_module("tool", "local = \n").unwrap_err();
        assert_eq!(error.module, "tool");
        assert_eq!(error.line, None);
    }

    #[test]
    fn render_native_should_write_one_field_per_member_and_declare_the_handle_types() {
        let members = [
            member("os", "stat", "(path: string) -> (Info?, string?)"),
            member("os", "SIGNAL_EXIT_BASE", "number"),
            member("os", "exit", "(code: (number | boolean)?) -> never"),
            member("Info", "size", "number"),
            member("_hidden", "skipped", "number"),
        ];
        let files = render_native(&members).unwrap();
        let names: Vec<&str> = files.keys().map(String::as_str).collect();
        assert_eq!(names, ["handles.lua", "os.lua"]);
        let os = &files["os.lua"];
        assert!(os.contains("---@class dev.os\n"));
        assert!(os.contains("---@field SIGNAL_EXIT_BASE number\n"));
        assert!(os.contains("---@field exit fun(code: (number | boolean)?)\n"));
        assert!(os.contains("---@field stat fun(path: string): dev.Info?, string?\n"));
        assert!(files["handles.lua"].contains("---@class dev.Info\n---@field size number"));
    }

    #[test]
    fn render_native_should_name_the_member_whose_signature_has_no_luals_form() {
        let members = [member("os", "pack", "<T...>(T...) -> T...")];
        let error = render_native(&members).unwrap_err();
        assert_eq!(error.module, "os.pack");
        assert!(error.message.contains("generic pack"), "{error}");
    }

    #[test]
    fn every_embedded_luals_file_should_parse_as_lua_with_known_annotations() {
        let mut files = Vec::new();
        embedded_files("luals", &mut files);
        let mut modules = Vec::new();
        embedded_files("luau/dev", &mut modules);
        let wanted = modules
            .iter()
            .filter(|(path, _)| !path.starts_with("luau/dev/commands/"))
            .count();
        assert_eq!(files.len(), wanted);
        for (path, text) in &files {
            assert_known_forms(path, text);
        }
    }

    #[test]
    fn render_module_should_write_generics_untyped_parameters_and_loose_types() {
        let source = "local M = {}\nexport type Box<T> = { item: T, any: A & B, same: typeof(M), [string]: T }\nfunction M.keep<T>(value: T, rest): T\nend\nfunction M:skip(x: number)\nend\nreturn M\n";
        let text = render_module("tool", source).unwrap();
        assert!(text.contains("---@class dev.tool.Box<T>\n"), "{text}");
        assert!(text.contains("---@field item T\n"));
        assert!(text.contains("---@field [string] T\n"));
        assert!(text.contains("---@field any any\n"));
        assert!(text.contains("---@field same any\n"));
        assert!(
            text.contains("---@field keep fun(value: T, rest: any): T\n"),
            "{text}"
        );
        assert!(!text.contains("skip"));
    }

    #[test]
    fn registered_native_files_should_parse_as_lua_with_known_annotations() {
        let lua = crate::runtime::new().unwrap();
        crate::modules::register(&lua, &crate::flags::Flags::default()).unwrap();
        let members: Vec<LualsMember> = crate::luau::records()
            .into_iter()
            .map(|record| LualsMember {
                signature: record.signature(),
                module: record.module.to_owned(),
                name: record.name.to_owned(),
            })
            .collect();
        let files = render_native(&members).unwrap();
        assert!(files.contains_key("os.lua") && files.contains_key("handles.lua"));
        for (name, text) in files {
            assert_known_forms(&name, &text);
        }
    }

    #[test]
    fn rendered_native_files_should_parse_as_lua_with_known_annotations() {
        let members = [
            member("os", "stat", "(path: string) -> (Info?, string?)"),
            member("Info", "size", "number"),
        ];
        for (name, text) in render_native(&members).unwrap() {
            assert_known_forms(&name, &text);
        }
    }
}
