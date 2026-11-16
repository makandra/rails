require 'abstract_unit'
require 'tmpdir'
require 'fileutils'

module PathSetFindTemplateInViewPathTests
  def setup
    @root = File.expand_path(Dir.mktmpdir)
    @view_path = File.join(@root, 'views')
    FileUtils.mkdir_p(File.join(@view_path, 'pages'))
    FileUtils.mkdir_p(File.join(@root, 'views_backup'))
    write(File.join(@view_path, 'pages', 'inside.erb'))
    write(File.join(@root, 'views_backup', 'sibling.erb'))
    write(File.join(@root, 'outside.erb'))
    @path_set = ActionView::PathSet.new([new_path(@view_path)])
  end

  def teardown
    FileUtils.rm_rf(@root)
  end

  def test_finds_a_template_by_its_relative_path
    assert_equal File.join(@view_path, 'pages', 'inside.erb'), @path_set.find_template_in_view_path('pages/inside').filename
  end

  def test_finds_a_file_inside_the_view_path
    path = File.join(@view_path, 'pages', 'inside.erb')
    assert_equal path, File.expand_path(@path_set.find_template_in_view_path(path).filename)
  end

  def test_finds_a_file_inside_the_view_path_reached_through_dot_dot
    path = File.join(@view_path, 'pages', '..', 'pages', 'inside.erb')
    assert_equal File.join(@view_path, 'pages', 'inside.erb'), File.expand_path(@path_set.find_template_in_view_path(path).filename)
  end

  def test_does_not_find_a_file_outside_the_view_path
    path = File.join(@root, 'outside.erb')
    assert_raises(ActionView::MissingTemplate) { @path_set.find_template_in_view_path(path) }
  end

  def test_does_not_find_a_file_outside_the_view_path_reached_through_dot_dot
    path = File.join(@view_path, '..', 'outside.erb')
    assert File.file?(path)
    assert_raises(ActionView::MissingTemplate) { @path_set.find_template_in_view_path(path) }
  end

  def test_does_not_find_a_file_in_a_sibling_directory_sharing_the_view_path_prefix
    path = File.join(@root, 'views_backup', 'sibling.erb')
    assert_raises(ActionView::MissingTemplate) { @path_set.find_template_in_view_path(path) }
  end

  def test_does_not_find_a_file_outside_the_view_path_through_a_relative_path_with_dot_dot
    assert_raises(ActionView::MissingTemplate) { @path_set.find_template_in_view_path('pages/../../outside.erb') }
    assert_raises(ActionView::MissingTemplate) { @path_set.find_template_in_view_path('pages/../../outside') }
  end

  def test_does_not_find_a_file_outside_the_view_path_through_a_slash_prefixed_relative_path_with_dot_dot
    assert_raises(ActionView::MissingTemplate) { @path_set.find_template_in_view_path('/pages/../../outside.erb') }
    assert_raises(ActionView::MissingTemplate) { @path_set.find_template_in_view_path('/pages/../../outside') }
  end

  def test_find_template_still_finds_files_outside_the_view_path
    path = File.join(@root, 'outside.erb')
    assert_equal path, @path_set.find_template(path).filename
  end

  private

  def write(path)
    File.open(path, 'w') { |f| f.write('secret') }
  end
end

class PathSetWithReloadablePathFindTemplateInViewPathTest < Test::Unit::TestCase
  include PathSetFindTemplateInViewPathTests

  def new_path(path)
    ActionView::ReloadableTemplate::ReloadablePath.new(path)
  end
end

class PathSetWithEagerPathFindTemplateInViewPathTest < Test::Unit::TestCase
  include PathSetFindTemplateInViewPathTests

  def new_path(path)
    ActionView::Template::EagerPath.new(path)
  end
end
