defmodule Redus.ImageTest do
  use ExUnit.Case

  alias Redus.{Image, MediaFixtures}

  @tag :tmp_dir
  test "normalizes all supported formats to bounded WebP and drops source EXIF", %{tmp_dir: dir} do
    png = Path.join(dir, "source.png")
    jpg = Path.join(dir, "source.jpg")
    webp = Path.join(dir, "source.webp")
    heic = Path.join(dir, "source.heic")
    File.write!(png, MediaFixtures.png())
    File.write!(heic, MediaFixtures.heic())

    for path <- [jpg, webp], do: assert({_, 0} = System.cmd("vips", ["copy", png, path]))
    assert {_, 0} = System.cmd("vipsheader", ["-f", "exif-data", heic])

    for path <- [png, jpg, webp, heic] do
      assert {:ok,
              %Image{data: <<"RIFF", _::32, "WEBP", _::binary>> = data, width: 16, height: 24}} =
               Image.normalize(path, Path.basename(path), :avatar)

      normalized = Path.join(dir, "normalized.webp")
      File.write!(normalized, data)

      assert {_, 1} =
               System.cmd("vipsheader", ["-f", "exif-data", normalized], stderr_to_stdout: true)
    end
  end

  @tag :tmp_dir
  test "applies orientation before dropping EXIF", %{tmp_dir: dir} do
    png = Path.join(dir, "upright.png")
    jpg = Path.join(dir, "rotated.jpg")
    File.write!(png, MediaFixtures.png())
    assert {_, 0} = System.cmd("vips", ["copy", png, jpg])

    normal = <<0x12, 0x01, 3, 0, 1, 0, 0, 0, 1, 0, 0, 0>>
    rotated = <<0x12, 0x01, 3, 0, 1, 0, 0, 0, 6, 0, 0, 0>>
    input = File.read!(jpg)
    assert :binary.match(input, normal) != :nomatch
    File.write!(jpg, :binary.replace(input, normal, rotated))

    assert {:ok, %Image{width: 24, height: 16}} = Image.normalize(jpg, "rotated.jpg", :photo)
  end

  @tag :tmp_dir
  test "resizes detailed photos again rather than rejecting a valid upload", %{tmp_dir: dir} do
    ppm = Path.join(dir, "detail.ppm")
    jpg = Path.join(dir, "detail.jpg")
    {pixels, _} = :rand.bytes_s(2048 * 2048 * 3, :rand.seed_s(:exsss, {1, 2, 3}))
    File.write!(ppm, ["P6\n2048 2048\n255\n", pixels])
    assert {_, 0} = System.cmd("vips", ["copy", ppm, jpg <> "[Q=94]"])
    assert File.stat!(jpg).size <= Image.max_input_bytes()

    assert {:ok, %Image{width: 1024, height: 1024, data: data}} =
             Image.normalize(jpg, "detail.jpg", :photo)

    assert byte_size(data) <= 2_000_000
  end

  @tag :tmp_dir
  test "a missing image supervisor makes processing unavailable without crashing", %{tmp_dir: dir} do
    path = Path.join(dir, "upload.png")
    File.write!(path, MediaFixtures.png())

    :ok = Supervisor.terminate_child(Redus.Supervisor, Redus.ImageTasks)

    try do
      assert {:error, :unavailable} = Image.normalize(path, "upload.png", :photo)
    after
      {:ok, _} = Supervisor.restart_child(Redus.Supervisor, Redus.ImageTasks)
    end

    assert {:ok, %Image{}} = Image.normalize(path, "upload.png", :photo)
  end

  @tag :tmp_dir
  test "checks actual image data and the upload limit", %{tmp_dir: dir} do
    path = Path.join(dir, "upload")
    File.write!(path, MediaFixtures.png())
    assert {:error, :invalid_image} = Image.normalize(path, "mislabeled.heic", :photo)

    File.write!(path, binary_part(MediaFixtures.png(), 0, 16))
    assert {:error, :invalid_image} = Image.normalize(path, "broken.png", :photo)

    File.write!(path, [MediaFixtures.png(), :binary.copy(<<0>>, Image.max_input_bytes())])
    assert {:error, :invalid_image} = Image.normalize(path, "large.png", :photo)
  end
end
